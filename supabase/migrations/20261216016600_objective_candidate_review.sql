-- Append-only decisions about retained turn references. No answer copies or execution grants.
begin;

alter table private.objective_clarification_history
  add column review_request uuid,
  add column review_digest bytea,
  add column replaces uuid,
  add column turn_reference jsonb;
revoke insert, update, delete, truncate on private.objective_clarification_history from public, anon, authenticated;
create unique index objective_review_request on private.objective_clarification_history(objective_id, review_request)
  where review_request is not null;
create unique index objective_review_replacement on private.objective_clarification_history(objective_id, replaces)
  where replaces is not null;

create function private.erase_objective_turn_reviews() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  delete from private.objective_clarification_history where objective_id=new.id and review_request is not null;
  return new;
end $$;
revoke all on function private.erase_objective_turn_reviews() from public, anon, authenticated, service_role;
create trigger erase_objective_turn_reviews after update of erased_at on private.objective_intakes
  for each row when (new.erased_at is not null and old.erased_at is null)
  execute function private.erase_objective_turn_reviews();

create function public.objective_candidate_review(
  p_workspace uuid,p_id uuid,p_version integer,p_action text,p_request uuid,
  p_anchor uuid,p_turn uuid,p_previous uuid,p_digest text,p_reason text
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
  a uuid:=auth.uid();
  i private.objective_intakes%rowtype;
  prior private.objective_clarification_history%rowtype;
  receipt private.objective_clarification_history%rowtype;
  anchor uuid;
  fingerprint bytea;
  ref jsonb;
  snapshot jsonb;
  events jsonb;
  remaining integer;
  active integer;
  scope jsonb;
begin
  if a is null or private.job_actor_allowed(p_workspace,a) is not true
     or private.workspace_feature_allowed(p_workspace,'knowledge') is not true then
    raise exception 'Workspace unavailable' using errcode='42501';
  end if;
  select * into i from private.objective_intakes
    where id=p_id and workspace_id=p_workspace and actor_id=a for update;
  if not found or i.erased_at is not null or i.cancelled_at is not null or i.expires_at<=clock_timestamp()
     or i.admitted_proposal is not null or i.version is distinct from p_version then
    raise exception 'Review the current objective' using errcode='23505';
  end if;
  anchor:=(i.intake->>'conversation_anchor')::uuid;
  if anchor is null or (p_anchor is not null and p_anchor<>anchor) then
    raise exception 'Review the conversation anchor' using errcode='23505';
  end if;
  scope:=jsonb_build_object('actor_id',a,'workspace_id',p_workspace,'id',p_id,
     'intake_version',p_version,'anchor_turn_id',anchor,'execution_authorized',false);

  -- A selection consumes one receipt and must leave room for its withdrawal.
  -- Superseded intake versions count toward storage but no longer need a withdrawal.
  select 32-count(*),count(*) filter(where h.intake_version=p_version
    and h.clarification_type in ('candidate_selection','candidate_correction')
    and not exists(select from private.objective_clarification_history x
                   where x.objective_id=p_id and x.replaces=h.id))
    into remaining,active from private.objective_clarification_history h
    where h.objective_id=p_id and h.review_request is not null;
  if p_action='read' then
    snapshot:=public.objective_turn_choices(p_workspace,p_id,p_version);
    select coalesce(jsonb_agg(jsonb_build_object('candidate_id',h.id,'candidate_turn_id',h.candidate_turn_id,
        'previous_candidate_id',h.replaces,'action',h.clarification_type,'created_at',h.created_at,
        'reference',h.turn_reference,'available',exists(
          select from jsonb_array_elements(snapshot->'choices') t where t->'reference'=h.turn_reference))
        order by h.created_at,h.id),'[]'::jsonb)
      into events from private.objective_clarification_history h
      where h.objective_id=p_id and h.actor_id=a and h.workspace_id=p_workspace
        and h.intake_version=p_version and h.review_request is not null and h.anchor_turn_id=anchor;
    return scope||jsonb_build_object('events',events,'can_select',remaining>=active+2);
  end if;

  if p_action is null or p_action not in ('candidate_selection','candidate_correction','candidate_invalidation')
     or p_request is null or (p_action='candidate_selection')<>(p_previous is null)
     or (p_action<>'candidate_invalidation' and (p_turn is null or p_anchor is null))
     or (p_action='candidate_correction' and p_digest is null)
     or (p_digest is not null and p_digest !~ '^[0-9a-f]{64}$')
     or (p_action<>'candidate_correction' and (p_reason is null or length(btrim(p_reason)) not between 1 and 400)) then
    raise exception 'Invalid review' using errcode='22023';
  end if;
  fingerprint:=sha256(convert_to(jsonb_build_array(p_version,p_action,p_anchor,p_turn,p_previous,p_digest,p_reason)::text,'UTF8'));
  select * into receipt from private.objective_clarification_history
    where objective_id=p_id and review_request=p_request;
  if found then
    if receipt.review_digest is distinct from fingerprint then
      raise exception 'Review identity already bound' using errcode='23505';
    end if;
  else
    if remaining<1 or (p_action='candidate_selection' and remaining<active+2)
       or (p_action='candidate_correction' and remaining<active+1) then
      raise exception 'Review limit reached' using errcode='23505';
    end if;
    if p_previous is not null then
      select * into prior from private.objective_clarification_history h
        where h.id=p_previous and h.objective_id=p_id and h.actor_id=a and h.workspace_id=p_workspace
          and h.intake_version=p_version and h.anchor_turn_id=anchor and h.review_request is not null
          and h.clarification_type in ('candidate_selection','candidate_correction')
          and not exists(select from private.objective_clarification_history x
                         where x.objective_id=p_id and x.replaces=h.id);
      if not found then raise exception 'Selection changed' using errcode='23505'; end if;
    end if;
    if p_action='candidate_invalidation' then
      if p_turn is not null and p_turn<>prior.candidate_turn_id then
        raise exception 'Selection changed' using errcode='23505';
      end if;
      ref:=prior.turn_reference;
    else
      snapshot:=public.objective_turn_choices(p_workspace,p_id,p_version);
      select t->'reference' into ref from jsonb_array_elements(snapshot->'choices') t
        where t#>>'{reference,id}'=p_turn::text;
      if ref is null or (p_digest is not null and ref->>'digest' is distinct from p_digest)
         or exists(select from private.objective_clarification_history h
            where h.objective_id=p_id and h.intake_version=p_version and h.review_request is not null
              and h.candidate_turn_id=p_turn and h.clarification_type<>'candidate_invalidation'
              and not exists(select from private.objective_clarification_history x
                             where x.objective_id=p_id and x.replaces=h.id)) then
        raise exception 'Review a current unselected turn' using errcode='23505';
      end if;
    end if;
    insert into private.objective_clarification_history(objective_id,workspace_id,actor_id,intake_version,
      clarification_type,anchor_turn_id,candidate_turn_id,review_request,review_digest,replaces,turn_reference,created_at)
      values(p_id,p_workspace,a,p_version,p_action,anchor,(ref->>'id')::uuid,p_request,fingerprint,p_previous,ref,clock_timestamp())
      returning * into receipt;
  end if;
  return scope||jsonb_build_object('request_id',receipt.review_request,'action',receipt.clarification_type,
     'candidate_id',receipt.id,'previous_candidate_id',receipt.replaces,'candidate_turn_id',receipt.candidate_turn_id,
     'reference',receipt.turn_reference);
end $$;
revoke all on function public.objective_candidate_review(uuid,uuid,integer,text,uuid,uuid,uuid,uuid,text,text)
  from public,anon,authenticated,service_role;
grant execute on function public.objective_candidate_review(uuid,uuid,integer,text,uuid,uuid,uuid,uuid,text,text)
  to authenticated;
commit;
