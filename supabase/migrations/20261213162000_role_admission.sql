begin;
-- An additional deny list for new durable work. No grants and no changes to
-- membership, existing work, direct chat, data reads or provider restrictions.
create table private.job_denials (
  workspace_id uuid not null references public.workspaces on delete cascade,
  revision integer not null check(revision>0),
  changed_by uuid references auth.users on delete set null,
  changed_at timestamptz not null default clock_timestamp(),
  restrictions jsonb not null check(jsonb_typeof(restrictions)='array' and jsonb_array_length(restrictions)<=27),
  primary key(workspace_id,revision)
);
alter table private.job_denials enable row level security;
alter table private.job_denials force row level security;
revoke all on private.job_denials from public,anon,authenticated,service_role;

create function private.role_admission_guard() returns trigger
language plpgsql security definer set search_path='' as $$
declare restrictions jsonb; membership text;
begin
  perform pg_advisory_xact_lock(hashtextextended(new.workspace_id::text,26));
  select p.restrictions into restrictions from private.job_denials p
    where p.workspace_id=new.workspace_id order by p.revision desc limit 1;
  if restrictions is null or restrictions='[]'::jsonb then return new; end if;
  select role::text into membership from public.workspace_members where workspace_id=new.workspace_id
    and user_id=new.actor_id and status='active' for share;
  if membership is null or restrictions @> jsonb_build_array(jsonb_build_object('role',membership,'kind',new.kind)) then
    raise exception 'Role cannot start this job' using errcode='42501';
  end if;
  return new;
end $$;
revoke all on function private.role_admission_guard() from public,anon,authenticated,service_role;
create trigger role_admission after insert on private.durable_jobs for each row execute function private.role_admission_guard();

create function private.role_admission_impl(w uuid,expected integer,denied jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); owner boolean; editable boolean; current_policy private.job_denials%rowtype;
begin
  select role='owner' into owner from public.workspace_members where workspace_id=w and user_id=actor
    and status='active' and role in ('owner','admin') for share;
  if not found or not private.job_actor_allowed(w,actor) then raise exception 'Forbidden' using errcode='42501'; end if;
  editable:=owner and coalesce(current_setting('app.thinkframe_limit_writes',true)='on',false);
  if expected is not null then
    if not editable then raise exception 'Forbidden' using errcode='42501'; end if;
    perform pg_advisory_xact_lock(hashtextextended(w::text,26));
  end if;
  select * into current_policy from private.job_denials where workspace_id=w order by revision desc limit 1;
  if expected is not null then
    if expected<>coalesce(current_policy.revision,0) then raise exception 'Policy changed' using errcode='23505'; end if;
    if jsonb_typeof(denied) is distinct from 'array' or jsonb_array_length(denied)>27
       or jsonb_array_length(denied)<>(select count(distinct x) from jsonb_array_elements(denied) x)
       or exists(select from jsonb_array_elements(denied) x where jsonb_typeof(x)<>'object'
         or x-'role'-'kind'<>'{}'::jsonb or jsonb_typeof(x->'role') is distinct from 'string'
         or jsonb_typeof(x->'kind') is distinct from 'string' or x->>'role' not in ('admin','manager','member')
         or x->>'kind' not in ('chat_response','comparison','agent_run','knowledge_ingest','team_run',
           'workflow_run','local_chat','gemini_chat','local_speech')) then
      raise exception 'Invalid admission policy' using errcode='22023';
    end if;
    insert into private.job_denials(workspace_id,revision,changed_by,restrictions)
      values(w,expected+1,actor,denied) returning * into current_policy;
    insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
      values(actor,w,'execution.role_admission.changed',jsonb_build_object('revision',expected+1,'rules',jsonb_array_length(denied)));
  end if;
  return jsonb_build_object('workspace_id',w,'revision',coalesce(current_policy.revision,0),'can_edit',editable,
    'restrictions',coalesce(current_policy.restrictions,'[]'::jsonb),
    'history',(select coalesce(jsonb_agg(to_jsonb(p) order by p.revision desc),'[]') from (
      select revision,changed_by,changed_at,restrictions from private.job_denials
        where workspace_id=w order by revision desc limit 10) p));
end $$;
create function public.role_admission(w uuid,expected integer,denied jsonb) returns jsonb
language sql security invoker set search_path='' as $$select private.role_admission_impl(w,expected,denied)$$;
revoke all on function public.role_admission(uuid,integer,jsonb),private.role_admission_impl(uuid,integer,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function public.role_admission(uuid,integer,jsonb),private.role_admission_impl(uuid,integer,jsonb) to authenticated;
commit;
