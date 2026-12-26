-- AAI-03. Exact initial support reservation for reviewed intakes only.
begin;
create or replace function private.submit_intelligence_route(
  p_workspace uuid,p_id uuid,p_prompt text,p_maximum integer,p_model text,p_route jsonb,
  p_binding text,p_evidence text,p_source uuid,p_source_digest text,p_decision text,
  p_seconds integer,p_consent boolean,p_tree_limit integer,p_revision integer,p_hosted_tokens integer
) returns jsonb language plpgsql security definer set search_path='' as $fn$
declare
  t private.route_roots%rowtype;
  root uuid:=p_id;
  hosted integer:=0;
  local_tokens integer:=0;
  payload jsonb;
  exact_grant jsonb; intake_plan jsonb; intake_limit integer;
  actor uuid:=auth.uid();
  prior private.route_decisions%rowtype;
  src jsonb;
  j private.durable_jobs%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) or p_consent is distinct from true
    or p_id is null or p_seconds is null or p_seconds not between 30 and 300 then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  select * into j from private.durable_jobs where id=p_id for update;
  if found then
    select * into prior from private.route_decisions where id=p_id;
    if not found or (j.actor_id,j.workspace_id,prior.decision,prior.model,prior.source_id,prior.binding)
      is distinct from (actor,p_workspace,p_decision,p_model,p_source,p_binding) or not (
        exists(select from private.local_ai_runs where id=p_id and prompt=p_prompt and max_output=p_maximum
          and model_route=p_route and expires_at>clock_timestamp()) or
        exists(select from private.gemini_chat_runs where id=p_id and prompt=p_prompt and max_output=p_maximum
          and p_route is null and expires_at>clock_timestamp())) then
      raise exception 'Decision conflict' using errcode='23505';
    end if;
  else
    if p_source is not null then
      src:=private.route_source(p_workspace,actor,p_source);
      if src is null or src->>'digest' is distinct from p_source_digest
        or (src->>'kind'='gemini_chat' and p_route is null) then
        raise exception 'Source changed' using errcode='42501';
      end if;
    end if;
    if src->'budget' is not null then
      root:=(src->'budget'->>'root_id')::uuid;
      select * into strict t from private.route_roots where root_id=root for update;
      if t.revision is distinct from p_revision or t.hosted_limit is distinct from p_tree_limit
        or t.expires_at<=clock_timestamp() or t.revision>=16 then
        raise exception 'Preview expired' using errcode='40001';
      end if;
    elsif p_revision is distinct from 0 then
      raise exception 'Source changed' using errcode='40001';
    end if;

    if p_route is null then
      payload:=private.hosted_objective_payload(p_prompt);
      hosted:=p_hosted_tokens;
      if payload is null or payload->>'root' is distinct from p_id::text
        or hosted is null or hosted<2
        or payload->'aggregate_total_limit' is distinct from to_jsonb(hosted) then
        raise exception 'Missing root allocation' using errcode='42501';
      end if;
      perform 1 from private.ai_gemini_owner_connections
        where user_id=actor and workspace_id=p_workspace for share;
      if p_evidence is null or not exists(
        select from jsonb_array_elements(private.route_models(p_workspace)) m
        where m->>'binding'=p_binding and m->>'model_id'=p_model and m->>'primary_model'='true'
      ) then
        raise exception 'Route changed' using errcode='42501';
      end if;
      perform public.submit_authorized_gemini(p_id,p_workspace,p_prompt,p_maximum,p_model,true);
    else
      local_tokens:=p_maximum+768;
      if root=p_id then
        select p.plan,coalesce((i.intake#>>'{ceilings,local_output_tokens}')::integer,5120)
          into intake_plan,intake_limit from private.objective_intakes i
          join private.objective_plan_revisions p on p.objective_id=i.id and p.proposal_id=i.admitted_proposal
          where i.id=p_id and i.actor_id=actor and i.workspace_id=p_workspace
            and p.intake_version=i.version and p.decision='accepted' and i.cancelled_at is null
            and i.erased_at is null and i.expires_at>clock_timestamp();
        if found then
          -- The root either runs one request or a reviewed local team. Independent
          -- graph legs reserve their own outputs only when actually admitted.
          local_tokens:=p_maximum+case when jsonb_typeof(intake_plan->'local_graph')='object'
            then (intake_plan#>>'{local_policy,support_tokens}')::integer else 0 end;
          if local_tokens is null or local_tokens<p_maximum or local_tokens>intake_limit
            or coalesce((intake_plan#>>'{local_token_budget,final_output_ceiling}')::integer,p_maximum)<>p_maximum then
            raise exception 'Objective allocation changed' using errcode='23505';
          end if;
        end if;
      end if;
      exact_grant:=private.graph_model_queued_grant(p_workspace,actor,p_id);
      if exact_grant is not null then
        if exact_grant->>'action' is distinct from 'local'
          or exact_grant->>'root_id' is distinct from root::text
          or exact_grant->>'review_digest' is distinct from p_decision
          or exact_grant->'selection'->>'prompt' is distinct from p_prompt
          or exact_grant->'selection'->'route' is distinct from p_route
          or (exact_grant->'selection'->>'max_output')::integer is distinct from p_maximum then
          raise exception 'Exact graph output allocation changed' using errcode='23505'; end if;
        local_tokens:=p_maximum;
      end if;
      if p_route->>'mode' is distinct from 'registered' or p_route->>'alias' is distinct from p_model
        or p_binding is not null or p_evidence is not null then
        raise exception 'Invalid deployment' using errcode='22023';
      end if;
      perform private.submit_local_ai_run_impl(p_id,p_workspace,'team',p_prompt,p_maximum,null);
      update private.local_ai_runs set model_route=p_route where id=p_id and model_route is null;
      if not found then raise exception 'Deployment conflict' using errcode='23505'; end if;
    end if;

    update private.durable_jobs set deadline=least(deadline,created_at+make_interval(secs=>p_seconds))
      where id=p_id and state='queued' and actor_id=actor and workspace_id=p_workspace
        and created_at>=transaction_timestamp() returning * into j;
    if not found then raise exception 'Decision conflict' using errcode='23505'; end if;

    insert into private.route_decisions(
      id,model,decision,binding,evidence,source_id,source_digest,grouped
    ) values(p_id,p_model,p_decision,p_binding,p_evidence,p_source,p_source_digest,true);

    if root=p_id then
      insert into private.route_roots(root_id,hosted_limit,expires_at)
        values(root,least(p_tree_limit,(select (i.intake#>>'{ceilings,hosted_tokens}')::integer
          from private.objective_intakes i where i.id=p_id and i.admitted_proposal is not null)),
          least(j.created_at+interval '1 hour',(select i.expires_at from private.objective_intakes i
            where i.id=p_id and i.admitted_proposal is not null)));
    end if;
    update private.route_roots set revision=revision+1,
        hosted_reserved=hosted_reserved+hosted,
        local_output_reserved=local_output_reserved+local_tokens
      where root_id=root and revision=p_revision and revision<16
        and expires_at>j.deadline
        and hosted<=hosted_limit-hosted_reserved
        and local_tokens<=coalesce((select b.output_limit from private.local_prompt_budgets b
          where b.root_id=root),5120)-greatest(local_output_reserved,
          coalesce((select b.output_reserved from private.local_prompt_budgets b where b.root_id=root),0))
      returning * into t;
    if not found then raise exception 'Shared budget exhausted' using errcode='42501'; end if;

    insert into private.route_legs(id,root_id,revision,hosted_tokens,local_output)
      values(p_id,root,t.revision,hosted,local_tokens);
  end if;

  select b.* into t from private.route_legs l
    join private.route_roots b using(root_id) where l.id=p_id;
  return jsonb_build_object('budget',private.route_budget_view(to_jsonb(t)),'id',j.id,
    'workspace_id',j.workspace_id,'actor_id',j.actor_id,'kind',j.kind,
    'state',j.state,'deadline',j.deadline,'decision',p_decision);
end
$fn$;

create function private.guard_intake_shared_ceiling() returns trigger
language plpgsql security definer set search_path='' as $body$
declare contract jsonb;
begin
  select intake into contract from private.objective_intakes where id=new.root_id and admitted_proposal is not null;
  if found and (new.hosted_limit>old.hosted_limit or new.expires_at>old.expires_at
      or new.local_output_reserved>coalesce((contract#>>'{ceilings,local_output_tokens}')::integer,5120)) then
    raise exception 'Intake root ceiling cannot be expanded' using errcode='23505';
  end if;
  return new;
end
$body$;
revoke all on function private.guard_intake_shared_ceiling() from public,anon,authenticated,service_role;
create trigger guard_intake_shared_ceiling before update of hosted_limit,expires_at,local_output_reserved on private.route_roots
for each row execute function private.guard_intake_shared_ceiling();
commit;
