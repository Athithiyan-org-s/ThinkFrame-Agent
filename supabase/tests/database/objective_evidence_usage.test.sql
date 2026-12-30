begin;
create extension if not exists pgtap with schema extensions;
select plan(1);

-- Reading receipts must neither create an admission nor disclose whether
-- another actor has one. Use the personal workspaces created on signup.
insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data) values
  ('bd900000-0000-4000-8000-000000000001','review-usage@example.test',now(),'{}'),
  ('bd900000-0000-4000-8000-000000000002','other-usage@example.test',now(),'{}');

do $usage$
declare
  owner_id constant uuid := 'bd900000-0000-4000-8000-000000000001';
  other_id constant uuid := 'bd900000-0000-4000-8000-000000000002';
  workspace uuid;
  target uuid := gen_random_uuid();
  proposal uuid := gen_random_uuid();
  signature text;
begin
  foreach signature in array array['public.objective_retained_usage(uuid,uuid)',
                                   'public.objective_evidence_usage(uuid,uuid,uuid,text)'] loop
    if has_function_privilege('anon',signature,'execute')
       or has_function_privilege('service_role',signature,'execute')
       or not has_function_privilege('authenticated',signature,'execute') then
      raise exception 'Unexpected caller grants for %',signature;
    end if;
  end loop;
  select id into strict workspace from public.workspaces where created_by=owner_id and kind='personal';
  perform set_config('request.jwt.claim.sub',owner_id::text,true);
  perform set_config('request.jwt.claim.role','authenticated',true);
  insert into private.objective_intakes(id,workspace_id,actor_id,intake,clarification_ids,created_at,expires_at)
    values(target,workspace,owner_id,'{"instructions":"Review the document","sources":[]}','{}',now(),now()+interval '1 hour');
  if public.objective_retained_usage(workspace,target) is distinct from '{}'::jsonb then
    raise exception 'Unadmitted objective reported usage';
  end if;
  begin
    perform public.objective_evidence_usage(workspace,target,proposal,repeat('a',64));
    raise exception 'Unreviewed proposal reported prompt receipts';
  exception when unique_violation then null;
  end;
  if exists(select from private.durable_jobs where id=target)
      or exists(select from private.objective_intakes where id=target and admitted_proposal is not null) then
    raise exception 'Receipt read admitted an objective';
  end if;

  perform set_config('request.jwt.claim.sub',other_id::text,true);
  begin
    perform public.objective_retained_usage(workspace,target);
    raise exception 'Read another workspace usage';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.objective_evidence_usage(workspace,target,proposal,repeat('a',64));
    raise exception 'Read another workspace evidence';
  exception when insufficient_privilege then null;
  end;
end;
$usage$;
select pass('Local evidence and resource reads require caller scope and a reviewed admission');
select * from finish();
rollback;
