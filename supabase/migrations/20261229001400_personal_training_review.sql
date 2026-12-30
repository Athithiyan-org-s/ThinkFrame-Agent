begin;
-- Preserve the existing actor-bound command and append only a coarse status.
alter function public.training_jobs(uuid,text,uuid,text,text,boolean) set schema private;
revoke all on function private.training_jobs(uuid,text,uuid,text,text,boolean)
  from public,anon,authenticated,service_role;

create function public.training_jobs(p_workspace uuid,p_action text,p_id uuid default null,
  p_profile text default null,p_decision text default null,p_consent boolean default false)
returns jsonb language plpgsql security definer set search_path='' as $$
declare report jsonb; jobs jsonb;
begin
  report:=private.training_jobs(p_workspace,p_action,p_id,p_profile,p_decision,p_consent);
  select coalesce(jsonb_agg(item||jsonb_build_object('platform_review',
    case
      when item->>'state' not in ('queued','running') then 'closed'
      when item->>'dispatch_fence' is not null then 'dispatched'
      when (item->>'deadline')::timestamptz<=clock_timestamp() or
           (item#>>'{profile,expires_at}')::timestamptz<=clock_timestamp() then 'expired'
      when private.training_execution_allowed((item->>'id')::uuid) then 'approved'
      when private.training_reviewer_active((item->>'id')::uuid) then 'paused'
      else 'awaiting_review'
    end) order by position),'[]'::jsonb) into jobs
  from jsonb_array_elements(report->'jobs') with ordinality as items(item,position)
  where item->>'workspace_id'=p_workspace::text and item->>'actor_id'=auth.uid()::text;
  if jsonb_array_length(jobs)<>jsonb_array_length(report->'jobs') then
    raise exception 'Training scope changed' using errcode='42501';
  end if;
  return jsonb_set(report,'{jobs}',jobs);
end
$$;
revoke all on function public.training_jobs(uuid,text,uuid,text,text,boolean)
  from public,anon,authenticated,service_role;
grant execute on function public.training_jobs(uuid,text,uuid,text,text,boolean) to authenticated;
notify pgrst,'reload schema';
commit;
