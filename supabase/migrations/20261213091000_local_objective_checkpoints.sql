-- Reuse the existing local run, lease, and terminal state. Only the local
-- worker can load or replace execution checkpoints. The caller projection
-- continues to release output exclusively through the fenced terminal result.
alter table private.local_ai_runs
  add column objective_checkpoint jsonb,
  add column objective_checkpoint_version integer not null default 0,
  add constraint local_objective_checkpoint_bound check (
    objective_checkpoint_version between 0 and 16
    and ((objective_checkpoint_version = 0) = (objective_checkpoint is null))
    and (objective_checkpoint is null or (
      jsonb_typeof(objective_checkpoint) = 'object' and
      octet_length(objective_checkpoint::text) <= 48000
    ))
  );

create function private.local_objective_checkpoint_impl(
  p_id uuid, p_worker uuid, p_fence bigint, p_expected integer, p_snapshot jsonb
)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  current_run private.local_ai_runs%rowtype;
begin
  -- This locks the existing job and rechecks the lease, deadline, cancel
  -- request, workspace membership, and all retained conversation context.
  perform private.read_local_ai_context_impl(p_id, p_worker, p_fence);
  select * into strict current_run from private.local_ai_runs where id = p_id;

  if p_expected is not null then
    if p_expected <> current_run.objective_checkpoint_version then
      raise exception 'Checkpoint revision changed' using errcode = '40001';
    end if;
    if p_snapshot is null then
      raise exception 'Missing checkpoint' using errcode = '22023';
    end if;
    update private.local_ai_runs
      set objective_checkpoint = p_snapshot,
          objective_checkpoint_version = objective_checkpoint_version + 1
      where id = p_id
      returning * into strict current_run;
  elsif p_snapshot is not null then
    raise exception 'Checkpoint revision required' using errcode = '22023';
  end if;

  return jsonb_build_object('version', current_run.objective_checkpoint_version,
                            'snapshot', current_run.objective_checkpoint);
end
$$;

create function public.local_objective_checkpoint(
  p_id uuid, p_worker uuid, p_fence bigint, p_expected integer default null, p_snapshot jsonb default null
)
returns jsonb
language sql security invoker set search_path = '' as $$
  select private.local_objective_checkpoint_impl(p_id, p_worker, p_fence, p_expected, p_snapshot)
$$;

revoke all on function private.local_objective_checkpoint_impl(uuid,uuid,bigint,integer,jsonb)
  from public, anon, authenticated, service_role;
revoke all on function public.local_objective_checkpoint(uuid,uuid,bigint,integer,jsonb)
  from public, anon, authenticated, service_role;
grant execute on function private.local_objective_checkpoint_impl(uuid,uuid,bigint,integer,jsonb)
  to service_role;
grant execute on function public.local_objective_checkpoint(uuid,uuid,bigint,integer,jsonb)
  to service_role;

-- Allow one recovery lease on newly accepted local objectives. Existing runs
-- keep their stored attempt allowance and results.
create or replace function private.submit_local_ai_run_impl(p_id uuid,p_workspace uuid,p_mode text,
  p_prompt text,p_max_output integer,p_parent uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); j private.durable_jobs%rowtype; r private.local_ai_runs%rowtype;
  prior private.durable_jobs%rowtype; previous private.local_ai_runs%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Forbidden' using errcode='42501';
  end if;
  if p_id is null or p_mode is null or p_mode not in ('chat','team')
    or p_prompt is null or octet_length(p_prompt) not between 1 and 4000 or length(btrim(p_prompt))=0
    or p_max_output is null or p_max_output not between 1 and 512
    or (p_mode='team' and (p_parent is not null or octet_length(p_prompt)>2000))
    or p_parent=p_id then
    raise exception 'Invalid local run' using errcode='22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  select * into j from private.durable_jobs where id=p_id;
  if found then
    select * into r from private.local_ai_runs where id=p_id and expires_at>clock_timestamp();
    if not found or (j.workspace_id,j.actor_id,j.kind,j.resource_id,r.mode,r.prompt,r.max_output,r.parent_id)
      is distinct from (p_workspace,actor,'local_chat',p_id,p_mode,p_prompt,p_max_output,p_parent) then
      raise exception 'Local run conflict' using errcode='23505';
    end if;
    return private.local_ai_projection(j,r);
  end if;
  -- Bound durable capacity per actor and workspace. Never refund a started run.
  perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||actor::text,8));
  if (select count(*) from private.durable_jobs where workspace_id=p_workspace
      and actor_id=actor and kind='local_chat' and created_at>clock_timestamp()-interval '1 hour')>=20
    or (select count(*) from private.durable_jobs where workspace_id=p_workspace
      and actor_id=actor and kind='local_chat' and state in ('queued','running'))>=2
    or (select count(*) from private.local_ai_runs lr join private.durable_jobs q on q.id=lr.id
      where q.workspace_id=p_workspace and q.actor_id=actor)>=200 then
    raise exception 'Local capacity reached' using errcode='22023';
  end if;
  if p_parent is not null then
    select * into prior from private.durable_jobs where id=p_parent and workspace_id=p_workspace
      and actor_id=actor and kind='local_chat' and state='succeeded' for share;
    if not found then raise exception 'Conversation unavailable' using errcode='42501'; end if;
    select * into previous from private.local_ai_runs where id=p_parent and mode='chat'
      and expires_at>clock_timestamp()+interval '5 minutes' for share;
    if not found or jsonb_typeof(prior.result->'text') is distinct from 'string'
      or octet_length(previous.prompt)+octet_length(prior.result->>'text')+octet_length(p_prompt)>8192 then
      raise exception 'Conversation context unavailable or too large' using errcode='22023';
    end if;
  end if;
  perform private.enqueue_durable_job_impl(p_id,p_workspace,actor,'local_chat',p_id,
    clock_timestamp()+interval '5 minutes',2);
  insert into private.local_ai_runs(id,mode,prompt,max_output,parent_id)
    values(p_id,p_mode,p_prompt,p_max_output,p_parent) returning * into r;
  select * into strict j from private.durable_jobs where id=p_id;
  return private.local_ai_projection(j,r);
end $$;

