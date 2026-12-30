-- Extend existing private library, managed copies and append-only template
-- events. Installation copies supported definitions only; never execution grants.
begin;

alter table private.template_events drop constraint template_events_actor_id_fkey;
alter table private.template_events alter column actor_id drop not null;
alter table private.template_events alter column copy_id drop not null;
alter table private.template_events add foreign key(actor_id) references auth.users on delete set null;
alter table private.template_events
  add column event_class text not null default 'installation' check(event_class in ('installation','publication','sharing','governance')),
  add column publisher uuid references auth.users on delete set null,
  add column fingerprint text check(fingerprint ~ '^[0-9a-f]{64}$'),
  add column listing_revision integer check(listing_revision between 1 and 2147483647),
  add column review_digest text check(review_digest ~ '^[0-9a-f]{64}$'),
  add column metadata jsonb check(metadata is null or jsonb_typeof(metadata)='object' and octet_length(metadata::text)<=16384);
create index template_listing_history on private.template_events(workspace_id,publisher,source_id,listing_revision desc)
  where event_class<>'installation';
create unique index template_listing_revision on private.template_events(workspace_id,publisher,source_id,listing_revision)
  where event_class<>'installation';
alter table private.template_installs
  add column review_digest text check(review_digest ~ '^[0-9a-f]{64}$'),
  add column manifest jsonb check(manifest is null or jsonb_typeof(manifest)='object' and octet_length(manifest::text)<=8192),
  add column listing_revision integer check(listing_revision between 1 and 2147483647);

-- Existing installation identities and command hashes remain unchanged.
update private.template_events e set publisher=i.publisher,fingerprint=i.fingerprint
  from private.template_installs i where (e.workspace_id,e.actor_id,e.copy_id)=(i.workspace_id,i.actor_id,i.copy_id)
    and exists(select 1 from auth.users u where u.id=i.publisher)
    and (e.source_id,e.source_revision)=(i.source_id,i.source_revision);

create function private.template_event_immutable() returns trigger
language plpgsql set search_path='' as $body$
begin
  if (to_jsonb(new)-'actor_id'-'publisher') is distinct from (to_jsonb(old)-'actor_id'-'publisher')
    or new.actor_id is distinct from old.actor_id and new.actor_id is not null
    or new.publisher is distinct from old.publisher and new.publisher is not null then
    raise exception 'Template history is immutable' using errcode='23505'; end if;
  return new;
end
$body$;
create trigger template_events_immutable before update on private.template_events
  for each row execute function private.template_event_immutable();

create function private.template_definition_immutable() returns trigger
language plpgsql set search_path='' as $body$
begin
  if (to_jsonb(new)-'published') is distinct from (to_jsonb(old)-'published') then
    raise exception 'Library definitions require a new version' using errcode='23505'; end if;
  return new;
end
$body$;
create trigger template_definition_immutable before update on private.workspace_library_versions
  for each row execute function private.template_definition_immutable();

create function private.template_manifest(p_version private.workspace_library_versions)
returns jsonb language plpgsql stable security definer set search_path='' as $body$
declare content jsonb:=p_version.content; node jsonb; policy jsonb; permissions text[]:=array[]::text[];
  dependencies jsonb:='[]'::jsonb; requirements jsonb:='[]'::jsonb; names text[]:=array[]::text[];
  capability text; selected text; support integer; maximum integer; manifest jsonb;
begin
  if p_version.kind='workflow' then
    if content-array['plan']<>'{}'::jsonb or jsonb_typeof(content->'plan') is distinct from 'array'
      or exists(select 1 from jsonb_array_elements(content->'plan') n where n->>'tool'='graph_advance') then
      raise exception 'Unsupported template definition' using errcode='22023'; end if;
    -- Reuse the actual authoritative node validator, including dependency and
    -- condition bounds. Internal controllers and external effects are excluded.
    perform private.validate_tool_workflow_plan(content->'plan');
    permissions:=array['workflows'];
    for node in select value from jsonb_array_elements(content->'plan') loop
      selected:=node->>'tool';
      if selected='knowledge_search' then capability:='knowledge';
      elsif selected='render_media' then capability:='media';
      else capability:='tools'; end if;
      if not capability=any(permissions) then permissions:=array_append(permissions,capability); end if;
      if not selected=any(names) then
        names:=array_append(names,selected);
        requirements:=requirements||jsonb_build_array(jsonb_build_object('capability',selected,
          'engine',case selected when 'knowledge_search' then 'postgresql-knowledge' when 'render_media' then 'procedural-media' else 'rust-sandbox' end,
          'execution_permission','new_exact_invocation','external_effect',false));
      end if;
      dependencies:=dependencies||jsonb_build_array(jsonb_build_object('node',node->>'id',
        'input_from',node->>'from_node','condition_from',node->'when'->>'node',
        'capability',selected,'fixed_input_digest',case when node ? 'input'
          then encode(sha256(convert_to(node->>'input','UTF8')),'hex') else null end));
    end loop;
    maximum:=0; support:=0;
  elsif p_version.kind='agent' then
    if content-array['policy','objective','max_output']<>'{}'::jsonb
      or not(content ?& array['objective','max_output'])
      or jsonb_typeof(content->'objective') is distinct from 'string'
      or length(btrim(content->>'objective'))<1 or octet_length(content->>'objective')>2000
      or jsonb_typeof(content->'max_output') is distinct from 'number'
      or coalesce(content->>'max_output','') !~ '^[0-9]{1,3}$' then
      raise exception 'Unsupported agent definition' using errcode='22023'; end if;
    maximum:=(content->>'max_output')::integer; policy:=nullif(content->'policy','null'::jsonb);
    if maximum not between 1 and 512 then raise exception 'Invalid output ceiling' using errcode='22023'; end if;
    if policy is not null then
      if jsonb_typeof(policy) is distinct from 'object' or policy-array['roles','support_tokens','parallelism']<>'{}'::jsonb
        or not(policy ?& array['roles','support_tokens','parallelism'])
        or jsonb_typeof(policy->'roles') is distinct from 'array' or jsonb_array_length(policy->'roles')>4
        or exists(select 1 from jsonb_array_elements(policy->'roles') r where jsonb_typeof(r)<>'string'
          or r#>>'{}' not in ('analyze','outline','critique','compose'))
        or jsonb_array_length(policy->'roles')<>(select count(distinct r) from jsonb_array_elements(policy->'roles') r)
        or jsonb_typeof(policy->'support_tokens') is distinct from 'number'
        or coalesce(policy->>'support_tokens','') !~ '^[0-9]{1,3}$'
        or jsonb_typeof(policy->'parallelism') is distinct from 'number'
        or coalesce(policy->>'parallelism','') !~ '^[1-2]$' then
        raise exception 'Unsupported specialist policy' using errcode='22023'; end if;
      support:=(policy->>'support_tokens')::integer;
      if support not between 0 and 768 then raise exception 'Invalid support ceiling' using errcode='22023'; end if;
    end if;
    permissions:=array['agents','local_inference'];
    requirements:=jsonb_build_array(jsonb_build_object('capability','registered_local_model',
      'engine','registered-local-worker','execution_permission','new_measured_prompt_and_resource_admission','external_effect',false));
  else raise exception 'Unsupported template kind' using errcode='22023'; end if;
  manifest:=jsonb_build_object('schema','thinkframe.template-manifest.v1','supported',true,'kind',p_version.kind,
    'permissions',to_jsonb(permissions),'dependencies',dependencies,'requirements',requirements,
    'declared_output_ceiling',maximum,'declared_support_ceiling',support,'exact_prompt_tokens_measured',false,
    'credentials','not_included','private_context','not_included','execution_grants','not_included',
    'execution_authorized',false,'content_is_untrusted',true);
  return manifest;
exception when sqlstate '22023' or sqlstate '42501' or invalid_text_representation or numeric_value_out_of_range then
  return jsonb_build_object('schema','thinkframe.template-manifest.v1','supported',false,'kind',p_version.kind,
    'reason','UNSUPPORTED_OR_PRIVILEGED_TEMPLATE','permissions','[]'::jsonb,'dependencies','[]'::jsonb,'requirements','[]'::jsonb,
    'declared_output_ceiling',0,'declared_support_ceiling',0,'exact_prompt_tokens_measured',false,
    'credentials','not_included','private_context','not_included','execution_grants','not_included',
    'execution_authorized',false,'content_is_untrusted',true);
end
$body$;

create function private.template_group_snapshot(p_workspace uuid,p_group uuid,p_actor uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $body$
declare board private.project_boards%rowtype; members jsonb;
begin
  select * into board from private.project_boards where workspace_id=p_workspace and id=p_group;
  if board.id is null or not private.job_actor_allowed(p_workspace,board.owner_id)
    or not exists(select 1 from private.project_members m where m.board=p_group and m.user_id=p_actor) then return null; end if;
  select coalesce(jsonb_agg(m.user_id::text order by m.user_id),'[]'::jsonb) into members
    from private.project_members m where m.board=p_group and private.job_actor_allowed(p_workspace,m.user_id);
  if jsonb_array_length(members) not between 1 and 25 then return null; end if;
  return jsonb_build_object('id',board.id,'name',board.name,'revision',board.revision,'members',members,
    'members_digest',private.graph_model_payload_digest(jsonb_build_object('workspace_id',p_workspace,'group_id',p_group,'members',members)));
end
$body$;

create function private.template_recipient_allowed(p_workspace uuid,p_actor uuid,p_recipient uuid)
returns boolean language sql stable security definer set search_path='' as $body$
  select private.job_actor_allowed(p_workspace,p_actor) and private.job_actor_allowed(p_workspace,p_recipient)
    and (p_actor=p_recipient or exists(select 1 from public.workspace_members where workspace_id=p_workspace
      and user_id=p_actor and status='active' and role in ('owner','admin'))
    or exists(select 1 from private.project_boards b join private.project_members a on a.board=b.id
      join private.project_members r on r.board=b.id where b.workspace_id=p_workspace and a.user_id=p_actor
      and r.user_id=p_recipient and private.job_actor_allowed(p_workspace,b.owner_id)))
$body$;

create function private.template_listing(p_workspace uuid,p_publisher uuid,p_source uuid)
returns jsonb language sql stable security definer set search_path='' as $body$
  select e.metadata||jsonb_build_object('revision',e.listing_revision,'publisher',e.publisher,
    'source_id',e.source_id,'source_revision',e.source_revision,'fingerprint',e.fingerprint)
  from private.template_events e where e.workspace_id=p_workspace and e.publisher=p_publisher and e.source_id=p_source
    and e.event_class<>'installation' order by e.listing_revision desc limit 1
$body$;

-- Backfill only the published state already present. This is provenance of a
-- retained listing, not newly manufactured author consent or an execution grant.
insert into private.template_events(id,workspace_id,actor_id,kind,copy_id,source_id,source_revision,
  action,command_digest,event_class,publisher,fingerprint,listing_revision,metadata)
select gen_random_uuid(),v.workspace_id,v.actor_id,v.kind,null,v.id,v.revision,'legacy_publication',
  sha256(convert_to(jsonb_build_array(v.workspace_id,v.actor_id,v.id,v.revision,private.template_hash(v::private.workspace_library_versions))::text,'UTF8')),
  'publication',v.actor_id,private.template_hash(v::private.workspace_library_versions),1,jsonb_build_object('schema','thinkframe.template-listing.v1',
    'status','listed','visibility','workspace','recipients','[]'::jsonb,'group_id',null,'group_revision',null,
    'members_digest',null,'expires_at',null,'blocked',false,'origin','retained_publication','previous_revision',0)
from private.workspace_library_versions v where v.published and v.kind in ('agent','workflow')
  and not exists(select 1 from private.workspace_library_versions newer where newer.workspace_id=v.workspace_id
    and newer.actor_id=v.actor_id and newer.id=v.id and newer.published and newer.revision>v.revision);

create function private.template_visible(p_workspace uuid,p_actor uuid,p_publisher uuid,p_source uuid,p_revision integer)
returns boolean language plpgsql stable security definer set search_path='' as $body$
declare listing jsonb; group_snapshot jsonb;
begin
  if not private.job_actor_allowed(p_workspace,p_actor) or not private.job_actor_allowed(p_workspace,p_publisher) then return false; end if;
  listing:=private.template_listing(p_workspace,p_publisher,p_source);
  if listing is null or listing->>'status'<>'listed' or listing->'blocked'='true'::jsonb
    or (listing->>'source_revision')::integer<>p_revision
    or listing->>'expires_at' is not null and (listing->>'expires_at')::timestamptz<=clock_timestamp()
    or not exists(select 1 from private.workspace_library_versions v where v.workspace_id=p_workspace
      and v.actor_id=p_publisher and v.id=p_source and v.revision=p_revision and v.published
      and private.template_hash(v::private.workspace_library_versions)=listing->>'fingerprint') then return false; end if;
  if p_actor=p_publisher then return true; end if;
  if listing->>'visibility'='workspace' then
    return exists(select 1 from public.workspace_members where workspace_id=p_workspace and user_id=p_publisher
      and status='active' and role in ('owner','admin'));
  elsif listing->>'visibility'='users' then
    return listing->'recipients' ? p_actor::text;
  elsif listing->>'visibility'='group' then
    group_snapshot:=private.template_group_snapshot(p_workspace,(listing->>'group_id')::uuid,p_publisher);
    return group_snapshot is not null and group_snapshot->>'members_digest'=listing->>'members_digest'
      and group_snapshot->'members' ? p_actor::text;
  end if;
  return false;
end
$body$;

revoke all on function private.template_event_immutable(),private.template_definition_immutable(),
  private.template_manifest(private.workspace_library_versions),private.template_group_snapshot(uuid,uuid,uuid),
  private.template_recipient_allowed(uuid,uuid,uuid),private.template_listing(uuid,uuid,uuid),
  private.template_visible(uuid,uuid,uuid,uuid,integer) from public,anon,authenticated,service_role;

create function private.template_install_review(p_workspace uuid,p_actor uuid,p_kind text,p_operation text,
  p_copy uuid,p_copy_revision integer,p_publisher uuid,p_source uuid,p_source_revision integer,p_fingerprint text)
returns jsonb language plpgsql stable security definer set search_path='' as $body$
declare source private.workspace_library_versions%rowtype; installed private.template_installs%rowtype;
  local_version private.workspace_library_versions%rowtype; listing jsonb; manifest jsonb; policy jsonb; missing jsonb;
  review jsonb;
begin
  if not private.job_actor_allowed(p_workspace,p_actor) or p_kind is null or p_kind not in ('agent','workflow')
    or p_operation is null or p_operation not in ('install','upgrade') or p_copy is null or p_publisher is null or p_source is null
    or p_source_revision is null or p_source_revision not between 1 and 100
    or p_copy_revision is null or p_copy_revision not between 0 and 99 then
    raise exception 'Invalid template review scope' using errcode='42501'; end if;
  select * into source from private.workspace_library_versions where workspace_id=p_workspace and actor_id=p_publisher
    and id=p_source and revision=p_source_revision and kind=p_kind;
  if source.id is null or private.template_hash(source) is distinct from p_fingerprint
    or not private.template_visible(p_workspace,p_actor,p_publisher,p_source,p_source_revision) then
    raise exception 'Exact shared definition unavailable' using errcode='42501'; end if;
  select * into installed from private.template_installs where workspace_id=p_workspace and actor_id=p_actor and copy_id=p_copy;
  select * into local_version from private.workspace_library_versions where workspace_id=p_workspace and actor_id=p_actor
    and id=p_copy order by revision desc limit 1;
  if p_operation='install' then
    if p_copy_revision<>0 or installed.copy_id is not null or local_version.id is not null
      or exists(select 1 from private.template_installs where workspace_id=p_workspace and actor_id=p_actor
        and publisher=p_publisher and source_id=p_source and kind=p_kind) then
      raise exception 'Installation target changed' using errcode='23505'; end if;
  elsif installed.copy_id is null or (installed.kind,installed.publisher,installed.source_id,installed.copy_revision)
      is distinct from (p_kind,p_publisher,p_source,p_copy_revision)
    or p_source_revision<=installed.source_revision or local_version.revision is distinct from installed.copy_revision
    or private.template_hash(local_version) is distinct from installed.fingerprint
    or exists(select 1 from private.workspace_library_versions where workspace_id=p_workspace and actor_id=p_actor
      and id=p_copy and published) then raise exception 'Preserve local changes before reviewing an update' using errcode='23505';
  end if;
  listing:=private.template_listing(p_workspace,p_publisher,p_source);
  manifest:=private.template_manifest(source); policy:=private.entitlement_subscription(p_workspace);
  select coalesce(jsonb_agg(feature order by feature),'[]'::jsonb) into missing
    from jsonb_array_elements_text(manifest->'permissions') feature
    where not private.workspace_feature_allowed(p_workspace,feature);
  review:=jsonb_build_object('schema','thinkframe.template-review.v1','workspace_id',p_workspace,'actor_id',p_actor,
    'kind',p_kind,'action',p_operation,'copy_id',p_copy,'copy_revision',p_copy_revision,
    'publisher',p_publisher,'source_id',p_source,'source_revision',p_source_revision,'fingerprint',p_fingerprint,
    'listing_revision',(listing->>'revision')::integer,'listing_digest',private.graph_model_payload_digest(listing),
    'manifest',manifest,'policy',jsonb_build_object('state',private.entitlement_effective_state(policy,clock_timestamp()),
      'revision',policy->'revision','missing_features',missing,'installation_copies_data_only',true),
    'execution_authorized',false,'grants_inherited',false);
  return review||jsonb_build_object('review_digest',private.graph_model_payload_digest(review));
end
$body$;
create function public.review_template_installation(p_workspace uuid,p_kind text,p_operation text,
  p_copy uuid,p_copy_revision integer,p_publisher uuid,p_source uuid,p_source_revision integer,p_fingerprint text)
returns jsonb language sql security definer set search_path='' as $body$
  select private.template_install_review(p_workspace,auth.uid(),p_kind,p_operation,p_copy,p_copy_revision,
    p_publisher,p_source,p_source_revision,p_fingerprint)
$body$;
revoke all on function private.template_install_review(uuid,uuid,text,text,uuid,integer,uuid,uuid,integer,text),
  public.review_template_installation(uuid,text,text,uuid,integer,uuid,uuid,integer,text)
  from public,anon,authenticated,service_role;
grant execute on function public.review_template_installation(uuid,text,text,uuid,integer,uuid,uuid,integer,text) to authenticated;

create function private.template_listing_receipt(p_event private.template_events)
returns jsonb language sql stable security definer set search_path='' as $body$
  select jsonb_build_object('id',p_event.id,'action',p_event.action,'publisher',p_event.publisher,
    'source_id',p_event.source_id,'source_revision',p_event.source_revision,'fingerprint',p_event.fingerprint,
    'listing_revision',p_event.listing_revision)
$body$;

create function private.template_change_listing(p_workspace uuid,p_kind text,p_change jsonb)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); actor_role text; source private.workspace_library_versions%rowtype;
  event private.template_events%rowtype; command uuid; publisher uuid; identity uuid; version integer; expected integer;
  action text; fingerprint text; listing jsonb; scope jsonb; metadata jsonb; snapshot jsonb; expires timestamptz;
  request_hash bytea; latest integer; recipient text; event_class text; blocked boolean;
begin
  select role::text into actor_role from public.workspace_members where workspace_id=p_workspace and user_id=actor and status='active' for share;
  if actor is null or actor_role is null or not private.job_actor_allowed(p_workspace,actor)
    or p_kind is null or p_kind not in ('agent','workflow') or jsonb_typeof(p_change) is distinct from 'object'
    or octet_length(p_change::text)>8192 or p_change->'consent' is distinct from 'true'::jsonb
    or jsonb_typeof(p_change->'reason') is distinct from 'string'
    or length(btrim(p_change->>'reason')) not between 1 and 200 or p_change->>'reason' ~ '[[:cntrl:]]' then
    raise exception 'Exact template governance confirmation required' using errcode='42501'; end if;
  command:=(p_change->>'id')::uuid; publisher:=(p_change->>'publisher')::uuid; identity:=(p_change->>'source_id')::uuid;
  version:=(p_change->>'source_revision')::integer; expected:=(p_change->>'listing_revision')::integer;
  fingerprint:=p_change->>'fingerprint'; action:=p_change->>'action';
  if command is null or publisher is null or identity is null or version is null or version not between 1 and 100
    or expected is null or expected not between 0 and 2147483646 or action is null
    or action not in ('publish','share_users','share_group','withdraw','restrict','restore')
    or coalesce(fingerprint,'') !~ '^[a-f0-9]{64}$' then raise exception 'Invalid governance identity' using errcode='22023'; end if;
  if action in ('publish','share_users','share_group') then
    if p_change-array['id','action','publisher','source_id','source_revision','fingerprint','listing_revision','consent','reason',
      'recipients','group_id','group_revision','members_digest','expires_at']<>'{}'::jsonb
      or not(p_change ?& array['recipients','group_id','group_revision','members_digest','expires_at']) then
      raise exception 'Exact sharing scope required' using errcode='22023'; end if;
  elsif p_change-array['id','action','publisher','source_id','source_revision','fingerprint','listing_revision','consent','reason']<>'{}'::jsonb then
    raise exception 'Unexpected governance fields' using errcode='22023'; end if;
  if action in ('restrict','restore') then
    if actor_role not in ('owner','admin') then raise exception 'Workspace administrator required' using errcode='42501'; end if;
  elsif publisher<>actor then raise exception 'Template author required' using errcode='42501'; end if;
  request_hash:=sha256(convert_to(p_change::text,'UTF8'));
  perform pg_advisory_xact_lock(hashtextextended(p_workspace::text,21616));
  perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||publisher::text,23));
  select * into event from private.template_events where id=command;
  if found then
    if (event.workspace_id,event.actor_id,event.kind,event.command_digest)
      is distinct from (p_workspace,actor,p_kind,request_hash) or event.event_class='installation' then
      raise exception 'Governance command identity conflict' using errcode='23505'; end if;
    -- An author's account may have been erased since this administrator's
    -- command. The stored command hash still proves the originally submitted
    -- publisher identity without requiring the deleted source to be restored.
    return jsonb_build_object('command_id',command,'receipt',private.template_listing_receipt(event)
      ||jsonb_build_object('publisher',publisher),'reused',true);
  end if;
  select * into source from private.workspace_library_versions where workspace_id=p_workspace and actor_id=publisher
    and id=identity and revision=version and kind=p_kind for update;
  if source.id is null or private.template_hash(source)<>fingerprint then
    raise exception 'Reviewed template changed' using errcode='23505'; end if;
  listing:=private.template_listing(p_workspace,publisher,identity);
  if coalesce((listing->>'revision')::integer,0)<>expected then raise exception 'Listing revision changed' using errcode='23505'; end if;
  blocked:=coalesce((listing->>'blocked')::boolean,false);
  if action in ('restrict','restore') then
    if listing is null or (listing->>'source_revision')::integer<>version or listing->>'fingerprint'<>fingerprint
      or action='restore' and not blocked then raise exception 'Current listing review required' using errcode='23505'; end if;
  else
    select max(revision) into latest from private.workspace_library_versions where workspace_id=p_workspace and actor_id=publisher and id=identity;
    if latest<>version then raise exception 'Latest owned version required' using errcode='23505'; end if;
  end if;
  if action in ('publish','share_users','share_group') then
    if blocked or private.template_manifest(source)->'supported' is distinct from 'true'::jsonb then
      raise exception 'Template restricted or unsupported' using errcode='42501'; end if;
    if jsonb_typeof(p_change->'recipients') is distinct from 'array' or jsonb_array_length(p_change->'recipients')>25
      or jsonb_array_length(p_change->'recipients')<>(select count(distinct r) from jsonb_array_elements(p_change->'recipients') r) then
      raise exception 'Invalid recipient scope' using errcode='22023'; end if;
    expires:=nullif(p_change->>'expires_at','')::timestamptz;
    scope:=jsonb_build_object('visibility',case action when 'publish' then 'workspace' when 'share_users' then 'users' else 'group' end,
      'recipients',p_change->'recipients','group_id',(p_change->>'group_id')::uuid,'group_revision',(p_change->>'group_revision')::integer,
      'members_digest',p_change->>'members_digest','expires_at',expires);
    if action='publish' then
      if actor_role not in ('owner','admin') or p_change->'recipients'<>'[]'::jsonb
        or p_change->>'group_id' is not null or p_change->>'group_revision' is not null
        or p_change->>'members_digest' is not null or expires is not null then
        raise exception 'Workspace publication requires administrative author scope' using errcode='42501'; end if;
    else
      if jsonb_typeof(p_change->'expires_at') is distinct from 'string'
        or coalesce(p_change->>'expires_at','') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]{1,6})?(Z|[+-][0-9]{2}:[0-9]{2})$'
        or expires is null or not isfinite(expires) or expires<=clock_timestamp() or expires>clock_timestamp()+interval '30 days' then
        raise exception 'Private sharing requires a bounded expiry' using errcode='22023'; end if;
      if action='share_users' then
        if jsonb_array_length(p_change->'recipients')<1 or p_change->>'group_id' is not null
          or p_change->>'group_revision' is not null or p_change->>'members_digest' is not null then
          raise exception 'Individual recipient scope required' using errcode='22023'; end if;
        for recipient in select value from jsonb_array_elements_text(p_change->'recipients') loop
          if recipient::uuid::text is distinct from recipient or not private.template_recipient_allowed(p_workspace,actor,recipient::uuid) then
            raise exception 'Recipient must be an authorized workspace contact' using errcode='42501'; end if;
        end loop;
      else
        if p_change->'recipients'<>'[]'::jsonb or p_change->>'group_id' is null then
          raise exception 'Exact private group required' using errcode='22023'; end if;
        perform 1 from private.project_boards where workspace_id=p_workspace and id=(p_change->>'group_id')::uuid for share;
        snapshot:=private.template_group_snapshot(p_workspace,(p_change->>'group_id')::uuid,actor);
        if snapshot is null or (snapshot->>'revision')::integer is distinct from (p_change->>'group_revision')::integer
          or snapshot->>'members_digest' is distinct from p_change->>'members_digest' then
          raise exception 'Private group membership changed' using errcode='23505'; end if;
      end if;
    end if;
    metadata:=scope||jsonb_build_object('status','listed','blocked',false);
    event_class:=case when action='publish' then 'publication' else 'sharing' end;
  else
    scope:=coalesce(listing-array['revision','publisher','source_id','source_revision','fingerprint'],
      jsonb_build_object('visibility','workspace','recipients','[]'::jsonb,'group_id',null,'group_revision',null,'members_digest',null,'expires_at',null));
    metadata:=scope||jsonb_build_object('status',case when action='restrict' then 'blocked' else 'withdrawn' end,
      'blocked',case when action='restrict' then true when action='restore' then false else blocked end);
    event_class:=case when action in ('restrict','restore') then 'governance' else 'publication' end;
  end if;
  metadata:=metadata||jsonb_build_object('schema','thinkframe.template-listing.v1','previous_revision',expected,
    'reason',p_change->>'reason','origin','explicit_author_or_administrator_command');
  insert into private.template_events(id,workspace_id,actor_id,kind,copy_id,source_id,source_revision,action,
    command_digest,event_class,publisher,fingerprint,listing_revision,metadata)
    values(command,p_workspace,actor,p_kind,null,identity,version,action,request_hash,event_class,publisher,fingerprint,expected+1,metadata)
    returning * into event;
  update private.workspace_library_versions set published=false where workspace_id=p_workspace and actor_id=publisher and id=identity and published;
  if metadata->>'status'='listed' then
    update private.workspace_library_versions set published=true where workspace_id=p_workspace and actor_id=publisher and id=identity and revision=version;
  end if;
  insert into public.audit_events(actor_user_id,workspace_id,event_type,metadata)
    values(actor,p_workspace,'marketplace.'||action,jsonb_build_object('command_id',command,'publisher',publisher,
      'source_id',identity,'source_revision',version,'listing_revision',expected+1,'fingerprint',fingerprint));
  return jsonb_build_object('command_id',command,'receipt',private.template_listing_receipt(event),'reused',false);
end
$body$;
revoke all on function private.template_listing_receipt(private.template_events),private.template_change_listing(uuid,text,jsonb)
  from public,anon,authenticated,service_role;

create function public.template_governance(p_workspace uuid,p_kind text,p_action text,p_query text,p_offset integer,
  p_publisher uuid default null,p_source uuid default null,p_change jsonb default null)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); administrator boolean; entries jsonb; groups jsonb; recipients jsonb; history jsonb;
  result jsonb; mutation jsonb:='{}'::jsonb; remaining bigint; recipient_count bigint;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) or p_kind is null or p_kind not in ('agent','workflow')
    or p_action is null or p_action not in ('list','history') or p_query is null or length(p_query)>80
    or p_offset is null or p_offset not between 0 and 30000 or (p_publisher is null)<>(p_source is null)
    or p_action='history' and p_source is null then raise exception 'Invalid governance scope' using errcode='42501'; end if;
  select role in ('owner','admin') into administrator from public.workspace_members
    where workspace_id=p_workspace and user_id=actor and status='active';
  if p_source is not null and p_publisher<>actor and not administrator then
    raise exception 'Template governance access denied' using errcode='42501'; end if;
  if p_change is not null then mutation:=private.template_change_listing(p_workspace,p_kind,p_change); end if;
  with own_versions as (
    select distinct on (v.id) v.* from private.workspace_library_versions v
      where v.workspace_id=p_workspace and v.actor_id=actor and v.kind=p_kind order by v.id,v.revision desc
  ), moderated as (
    select distinct on (e.publisher,e.source_id) e.publisher,e.source_id,e.source_revision
      from private.template_events e where administrator and e.workspace_id=p_workspace and e.kind=p_kind
        and e.event_class<>'installation' and e.publisher is not null and e.publisher<>actor
      order by e.publisher,e.source_id,e.listing_revision desc
  ), targets as (
    select v.* from own_versions v
    union all
    select v.* from moderated e join private.workspace_library_versions v
      on v.workspace_id=p_workspace and v.actor_id=e.publisher and v.id=e.source_id and v.revision=e.source_revision and v.kind=p_kind
  ), rows as (
    select v.actor_id as publisher,v.id as source_id,v.revision as source_revision,private.template_hash(v::private.workspace_library_versions) as fingerprint,
      v.title,v.project,v.actor_id=actor as own,v.actor_id=actor as can_manage,
      administrator and listing is not null as can_moderate,private.template_manifest(v::private.workspace_library_versions) as manifest,
      coalesce(listing,jsonb_build_object('schema','thinkframe.template-listing.v1','revision',0,'publisher',v.actor_id,
        'source_id',v.id,'source_revision',v.revision,'fingerprint',private.template_hash(v::private.workspace_library_versions),'status','unpublished',
        'visibility','private','recipients','[]'::jsonb,'group_id',null,'group_revision',null,'members_digest',null,
        'expires_at',null,'blocked',false)) as listing
    from targets v cross join lateral (select private.template_listing(p_workspace,v.actor_id,v.id) as listing) l
    where (p_publisher is null or (v.actor_id,v.id)=(p_publisher,p_source))
      and (p_query='' or strpos(lower(v.title||' '||v.project),lower(p_query))>0)
    order by v.created_at desc,v.actor_id,v.id limit 30 offset case when p_action='list' then p_offset else 0 end
  ) select coalesce(jsonb_agg(to_jsonb(r)),'[]'::jsonb) into entries from rows r;
  select coalesce(jsonb_agg(snapshot order by snapshot->>'name',snapshot->>'id'),'[]'::jsonb) into groups from (
    select private.template_group_snapshot(p_workspace,b.id,actor) as snapshot from private.project_boards b
      where b.workspace_id=p_workspace and exists(select 1 from private.project_members m where m.board=b.id and m.user_id=actor)
      order by b.name,b.id limit 100
  ) g where snapshot is not null;
  select count(*) into recipient_count from public.workspace_members m where m.workspace_id=p_workspace
    and m.user_id<>actor and private.template_recipient_allowed(p_workspace,actor,m.user_id);
  select coalesce(jsonb_agg(to_jsonb(r) order by r.id),'[]'::jsonb) into recipients from (
    select m.user_id as id,coalesce((select jsonb_agg(b.id order by b.id) from private.project_boards b
      where b.workspace_id=p_workspace and private.job_actor_allowed(p_workspace,b.owner_id)
        and exists(select 1 from private.project_members a where a.board=b.id and a.user_id=actor)
        and exists(select 1 from private.project_members r where r.board=b.id and r.user_id=m.user_id)),'[]'::jsonb) as groups
    from public.workspace_members m where m.workspace_id=p_workspace and m.user_id<>actor
      and private.template_recipient_allowed(p_workspace,actor,m.user_id)
    order by m.user_id limit 100 offset case when p_action='list' then p_offset else 0 end
  ) r;
  select count(*) into remaining from private.template_events e where e.workspace_id=p_workspace and e.kind=p_kind
    and e.event_class<>'installation' and (administrator or e.publisher=actor)
    and (p_publisher is null or (e.publisher,e.source_id)=(p_publisher,p_source));
  select coalesce(jsonb_agg(to_jsonb(h) order by h.created_at desc,h.id desc),'[]'::jsonb) into history from (
    select e.id,e.actor_id,e.publisher,e.source_id,e.source_revision,e.action,e.fingerprint,e.listing_revision,e.created_at,e.metadata
      from private.template_events e where e.workspace_id=p_workspace and e.kind=p_kind and e.event_class<>'installation'
        and (administrator or e.publisher=actor) and (p_publisher is null or (e.publisher,e.source_id)=(p_publisher,p_source))
      order by e.created_at desc,e.id desc limit 50 offset case when p_action='history' then p_offset else 0 end
  ) h;
  result:=jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'kind',p_kind,'can_admin',administrator,
    'entries',entries,'groups',groups,'recipients',recipients,
    'recipients_complete',recipient_count<=case when p_action='list' then p_offset else 0 end+100,
    'history',history,'history_complete',remaining<=case when p_action='history' then p_offset else 0 end+50,
    'execution_authorized',false);
  return result||mutation;
end
$body$;
revoke all on function public.template_governance(uuid,text,text,text,integer,uuid,uuid,jsonb)
  from public,anon,authenticated,service_role;
grant execute on function public.template_governance(uuid,text,text,text,integer,uuid,uuid,jsonb) to authenticated;

-- All legacy marketplace reads use the same exact audience check. Owned
-- library editing, version history and artifact/project functions are retained.
alter function private.workspace_library_impl(uuid,jsonb) rename to library_before_marketplace_governance;
revoke all on function private.library_before_marketplace_governance(uuid,jsonb) from public,anon,authenticated,service_role;
create function private.workspace_library_impl(p_workspace uuid,p_command jsonb)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); operation text:=p_command->>'operation'; category text:=p_command->>'kind';
  item uuid:=(p_command->>'id')::uuid; source private.workspace_library_versions%rowtype; listing jsonb;
  result jsonb; event_id uuid; metadata jsonb;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then raise exception 'Forbidden' using errcode='42501'; end if;
  if operation='market' then
    select coalesce(jsonb_agg(to_jsonb(v)),'[]'::jsonb) into result from (
      select v.* from private.workspace_library_versions v where v.workspace_id=p_workspace and v.kind=category and v.published
        and private.template_visible(p_workspace,actor,v.actor_id,v.id,v.revision)
        and private.template_manifest(v::private.workspace_library_versions)->'supported'='true'::jsonb
      order by v.created_at desc,v.id limit 30 offset coalesce((p_command->>'offset')::integer,0)
    ) v;
    return result;
  end if;
  if operation in ('publish','withdraw') then
    raise exception 'Review the exact listing fingerprint and audience before changing publication' using errcode='22023'; end if;
  if operation in ('save','delete') and category in ('workflow','agent') then
    perform pg_advisory_xact_lock(hashtextextended(p_workspace::text,21616));
    if operation='save' and (p_command->>'revision')::integer=0
      and exists(select 1 from private.template_events e where e.workspace_id=p_workspace and e.publisher=actor
        and e.source_id=item and e.event_class<>'installation')
      and not exists(select 1 from private.workspace_library_versions where workspace_id=p_workspace and actor_id=actor and id=item) then
      raise exception 'Retired template identity cannot be reused' using errcode='23505'; end if;
    if operation='delete' then
      select * into source from private.workspace_library_versions where workspace_id=p_workspace and actor_id=actor
        and id=item and revision=(p_command->>'revision')::integer and kind=category;
      listing:=private.template_listing(p_workspace,actor,item);
    end if;
  end if;
  result:=private.library_before_marketplace_governance(p_workspace,p_command);
  if operation='delete' and listing is not null and source.id is not null then
    event_id:=gen_random_uuid();
    metadata:=(listing-array['revision','publisher','source_id','source_revision','fingerprint'])||jsonb_build_object(
      'status','deleted','previous_revision',(listing->>'revision')::integer,'reason','Author erased the source definition',
      'origin','author_library_deletion');
    insert into private.template_events(id,workspace_id,actor_id,kind,copy_id,source_id,source_revision,action,command_digest,
      event_class,publisher,fingerprint,listing_revision,metadata)
      values(event_id,p_workspace,actor,category,null,item,source.revision,'delete',sha256(convert_to(p_command::text,'UTF8')),
        'publication',actor,private.template_hash(source),(listing->>'revision')::integer+1,metadata);
  end if;
  return result;
end
$body$;
revoke all on function private.workspace_library_impl(uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function private.workspace_library_impl(uuid,jsonb) to authenticated;
create or replace function public.workspace_library(p_workspace uuid,p_command jsonb)
returns jsonb language sql security invoker set search_path='' as $body$
  select private.workspace_library_impl(p_workspace,p_command)
$body$;

create or replace function public.template_manager(p_workspace uuid,p_kind text,p_action text,p_query text,p_offset integer,p_change jsonb)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); src private.workspace_library_versions%rowtype;
  local_version private.workspace_library_versions%rowtype; installed private.template_installs%rowtype;
  prior private.template_events%rowtype; command_id uuid; copy uuid; publisher_id uuid; source uuid; op text; fingerprint text;
  expected integer; stamp bytea; page jsonb; history jsonb; review jsonb; manifest jsonb; listing jsonb;
  receipt jsonb; mutation jsonb:='{}'::jsonb; copied_revision integer; reused boolean:=false;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then raise exception 'Forbidden' using errcode='42501'; end if;
  if p_kind is null or p_kind not in ('workflow','agent') or p_action is null or p_action not in ('catalog','installed')
    or p_query is null or length(p_query)>80 or p_offset is null or p_offset not between 0 and 30000 then
    raise exception 'Invalid search' using errcode='22023'; end if;
  if p_change is not null then
    if jsonb_typeof(p_change) is distinct from 'object' or p_change->'consent' is distinct from 'true'::jsonb
      or octet_length(p_change::text)>2048
      or p_change-array['id','copy_id','publisher','source_id','source_revision','copy_revision','fingerprint','operation','consent','review_digest']<>'{}'::jsonb then
      raise exception 'Exact installation confirmation required' using errcode='42501'; end if;
    command_id:=(p_change->>'id')::uuid; copy:=(p_change->>'copy_id')::uuid;
    publisher_id:=(p_change->>'publisher')::uuid; source:=(p_change->>'source_id')::uuid;
    expected:=(p_change->>'source_revision')::integer; op:=p_change->>'operation'; fingerprint:=p_change->>'fingerprint';
    if command_id is null or copy is null or publisher_id is null or source is null or expected is null
      or expected not between 1 and 100 or op is null or op not in ('install','upgrade','uninstall','detach')
      or coalesce(fingerprint,'') !~ '^[0-9a-f]{64}$' then raise exception 'Invalid installation identity' using errcode='22023'; end if;
    stamp:=sha256(convert_to(p_change::text,'UTF8'));
    perform pg_advisory_xact_lock(hashtextextended(p_workspace::text,21616));
    perform pg_advisory_xact_lock(hashtextextended(p_workspace::text||actor::text,23));
    select * into prior from private.template_events where id=command_id;
    if found then
      if (prior.workspace_id,prior.actor_id,prior.kind,prior.command_digest)
        is distinct from (p_workspace,actor,p_kind,stamp) or prior.event_class<>'installation' then
        raise exception 'Command conflict' using errcode='23505'; end if;
      reused:=true;
      receipt:=coalesce(prior.metadata->'receipt',jsonb_build_object('id',command_id,'action',op,'copy_id',copy,
        'copy_revision',(p_change->>'copy_revision')::integer+case when op in ('install','upgrade') then 1 else 0 end,
        'publisher',publisher_id,'source_id',source,'source_revision',expected,'fingerprint',fingerprint,'review_digest',prior.review_digest));
    else
      perform 1 from public.workspace_members where workspace_id=p_workspace and user_id in (actor,publisher_id)
        order by user_id for share;
      select * into installed from private.template_installs where workspace_id=p_workspace and actor_id=actor and copy_id=copy;
      select * into local_version from private.workspace_library_versions where workspace_id=p_workspace and actor_id=actor
        and id=copy order by revision desc limit 1 for update;
      if op in ('install','upgrade') then
        listing:=private.template_listing(p_workspace,publisher_id,source);
        if listing->>'visibility'='group' then
          perform 1 from private.project_boards where workspace_id=p_workspace and id=(listing->>'group_id')::uuid for share;
        end if;
        review:=private.template_install_review(p_workspace,actor,p_kind,op,copy,(p_change->>'copy_revision')::integer,
          publisher_id,source,expected,fingerprint);
        if p_change->>'review_digest' is distinct from review->>'review_digest'
          or review->'manifest'->'supported' is distinct from 'true'::jsonb then
          raise exception 'Review the exact template capabilities, permissions and current scope' using errcode='23505'; end if;
        if op='install' and (select count(*) from private.template_installs where workspace_id=p_workspace and actor_id=actor)>=300 then
          raise exception 'Installation capacity reached' using errcode='22023'; end if;
        select * into strict src from private.workspace_library_versions where workspace_id=p_workspace and actor_id=publisher_id
          and id=source and revision=expected and kind=p_kind for share;
        manifest:=private.template_manifest(src);
        if manifest is distinct from review->'manifest' then raise exception 'Template capabilities changed' using errcode='23505'; end if;
        copied_revision:=coalesce(installed.copy_revision,0)+1;
        perform private.workspace_library_impl(p_workspace,jsonb_build_object('operation','save','kind',p_kind,
          'id',copy,'revision',copied_revision-1,'title',src.title,'project',src.project,'content',src.content));
        insert into private.template_installs(workspace_id,actor_id,copy_id,kind,publisher,source_id,source_revision,
          copy_revision,fingerprint,review_digest,manifest,listing_revision)
          values(p_workspace,actor,copy,p_kind,publisher_id,source,expected,copied_revision,fingerprint,
            review->>'review_digest',manifest,(review->>'listing_revision')::integer)
          on conflict(workspace_id,actor_id,copy_id) do update set source_revision=excluded.source_revision,
            copy_revision=excluded.copy_revision,fingerprint=excluded.fingerprint,review_digest=excluded.review_digest,
            manifest=excluded.manifest,listing_revision=excluded.listing_revision;
      else
        if p_change->>'review_digest' is not null or installed.copy_id is null
          or (installed.kind,installed.publisher,installed.source_id,installed.copy_revision,installed.source_revision,installed.fingerprint)
            is distinct from (p_kind,publisher_id,source,(p_change->>'copy_revision')::integer,expected,fingerprint) then
          raise exception 'Installation changed' using errcode='23505'; end if;
        if op='uninstall' and (local_version.revision is distinct from installed.copy_revision
          or private.template_hash(local_version) is distinct from installed.fingerprint
          or exists(select 1 from private.workspace_library_versions where workspace_id=p_workspace and actor_id=actor and id=copy and published)) then
          raise exception 'Preserve local changes by detaching first' using errcode='23505'; end if;
        copied_revision:=installed.copy_revision;
        if op='uninstall' then
          perform private.workspace_library_impl(p_workspace,jsonb_build_object('operation','delete','kind',p_kind,'id',copy,'revision',copied_revision));
        end if;
        delete from private.template_installs where workspace_id=p_workspace and actor_id=actor and copy_id=copy;
      end if;
      receipt:=jsonb_build_object('id',command_id,'action',op,'copy_id',copy,'copy_revision',copied_revision,
        'publisher',publisher_id,'source_id',source,'source_revision',expected,'fingerprint',fingerprint,
        'review_digest',review->>'review_digest');
      insert into private.template_events(id,workspace_id,actor_id,kind,copy_id,source_id,source_revision,action,
        command_digest,event_class,publisher,fingerprint,review_digest,metadata)
        values(command_id,p_workspace,actor,p_kind,copy,source,expected,op,stamp,'installation',publisher_id,fingerprint,
          review->>'review_digest',jsonb_build_object('receipt',receipt,'manifest',manifest,'execution_authorized',false,'grants_inherited',false));
    end if;
    mutation:=jsonb_build_object('command_id',command_id,'receipt',receipt,'reused',reused);
  end if;
  with published as (
    select v.*,private.template_hash(v) as source_digest from private.workspace_library_versions v
      where v.workspace_id=p_workspace and v.kind=p_kind and v.published
        and private.template_visible(p_workspace,actor,v.actor_id,v.id,v.revision)
  ), owned as (
    select * from private.template_installs where workspace_id=p_workspace and actor_id=actor and kind=p_kind
  ), matches as (
    select case when v.id is not null then to_jsonb(v)-'source_digest' end as publication,v.source_digest as digest,
      to_jsonb(i)-'actor_id'-'workspace_id' as installation,
      case when i.copy_id is not null then not exists(select 1 from private.workspace_library_versions l
        where l.workspace_id=p_workspace and l.actor_id=actor and l.id=i.copy_id and l.revision=i.copy_revision
          and private.template_hash(l)=i.fingerprint)
        or exists(select 1 from private.workspace_library_versions l where l.workspace_id=p_workspace and l.actor_id=actor
          and l.id=i.copy_id and (l.revision>i.copy_revision or l.published)) end as changed,
      case when v.id is not null then private.template_manifest(row(v.workspace_id,v.actor_id,v.id,v.revision,
        v.kind,v.title,v.project,v.content,v.published,v.created_at)::private.workspace_library_versions) else i.manifest end as compatibility_review
    from published v full join owned i on v.actor_id=i.publisher and v.id=i.source_id
    where ((p_action='catalog' and v.id is not null) or (p_action='installed' and i.copy_id is not null))
      and (p_query='' or strpos(lower(coalesce(v.title,'')||' '||coalesce(v.project,'')||' '||coalesce(i.copy_id::text,'')),lower(p_query))>0)
    order by v.created_at desc nulls last,v.actor_id,v.id,i.copy_id limit 10 offset p_offset
  ) select coalesce(jsonb_agg(to_jsonb(x)),'[]'::jsonb) into page from matches x;
  select coalesce(jsonb_agg(to_jsonb(t) order by t.created_at desc,t.id desc),'[]'::jsonb) into history from (
    select id,action,copy_id,source_id,source_revision,created_at,publisher,fingerprint,review_digest,
      (metadata->'receipt'->>'copy_revision')::integer as copy_revision
    from private.template_events where workspace_id=p_workspace and actor_id=actor and kind=p_kind and event_class='installation'
      order by created_at desc,id desc limit 50) t;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'kind',p_kind,'entries',page,'history',history,
    'review_before_install',true,'execution_authorized',false)||mutation;
end
$body$;
revoke all on function public.template_manager(uuid,text,text,text,integer,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.template_manager(uuid,text,text,text,integer,jsonb) to authenticated;

commit;
