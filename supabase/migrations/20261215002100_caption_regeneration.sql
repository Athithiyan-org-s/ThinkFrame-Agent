-- Completed, independently authorized caption jobs may be explicitly adopted
-- as immutable generated tracks. This migration creates no inference queue.
begin;

alter table private.neural_caption_revisions
  add column origin text not null default 'user_edited' check(origin in ('generated','user_edited')),
  add column timing_revision integer not null default 0 check(timing_revision between 0 and revision),
  add column generation_job_id uuid,
  add column generation jsonb check(generation is null or jsonb_typeof(generation)='object' and octet_length(generation::text)<=4096),
  add column erased_at timestamptz;
alter table private.neural_caption_revisions alter column artifact drop not null;
alter table private.neural_caption_revisions alter column cues drop not null;
alter table private.neural_caption_revisions add constraint caption_generation_provenance check(
  (generation_job_id is null)=(generation is null)
  and (generation is null or generation->>'job_id'=generation_job_id::text)
  and ((origin='generated' and timing_revision=revision and generation_job_id is not null)
    or (origin='user_edited' and timing_revision<revision and ((timing_revision=0)=(generation_job_id is null))))
  and ((erased_at is null and artifact is not null and cues is not null)
    or (erased_at is not null and artifact is null and cues is null and generation_job_id is not null)));
create index caption_generation_parent on private.neural_caption_revisions(generation_job_id,job_id)
  where generation_job_id is not null;
alter table private.neural_caption_heads add column regeneration_requests jsonb not null default '[]'::jsonb
  check(jsonb_typeof(regeneration_requests)='array' and jsonb_array_length(regeneration_requests)<=63
    and octet_length(regeneration_requests::text)<=32768);

create or replace function private.immutable_caption_revision() returns trigger
language plpgsql set search_path='' as $$
begin
  if old.erased_at is null and new.erased_at is not null and new.artifact is null and new.cues is null
    and old.generation_job_id is not null
    and (to_jsonb(old)-array['artifact','cues','erased_at'])=(to_jsonb(new)-array['artifact','cues','erased_at']) then
    return new;
  end if;
  raise exception 'Caption revisions and generated timing identities are immutable' using errcode='42501';
end $$;

create function private.caption_request_history_immutable() returns trigger
language plpgsql set search_path='' as $$
begin
  if jsonb_array_length(new.regeneration_requests)<jsonb_array_length(old.regeneration_requests)
    or jsonb_array_length(new.regeneration_requests)>jsonb_array_length(old.regeneration_requests)+1
    or exists(select 1 from jsonb_array_elements(old.regeneration_requests) with ordinality old_entry(value,ordinal)
      where new.regeneration_requests->(old_entry.ordinal::integer-1) is distinct from old_entry.value)
    or (select count(*) from jsonb_array_elements(new.regeneration_requests))<>
       (select count(distinct value->>'request_id') from jsonb_array_elements(new.regeneration_requests)) then
    raise exception 'Caption adoption request history is append-only' using errcode='23505'; end if;
  return new;
end $$;
create trigger caption_request_history_immutable before update on private.neural_caption_heads
  for each row execute function private.caption_request_history_immutable();

create function private.erase_caption_generation_payloads(p_parent uuid) returns void
language plpgsql security definer set search_path='' as $$
begin
  update private.neural_caption_revisions r set artifact=null,cues=null,erased_at=clock_timestamp()
    where r.job_id=p_parent and r.generation_job_id is not null and r.erased_at is null
      and not exists(select 1 from private.neural_media n join private.durable_jobs q on q.id=n.id
        where n.id=r.generation_job_id and n.expires_at>clock_timestamp() and n.artifact is not null
          and q.state='succeeded' and q.workspace_id=r.workspace_id and q.actor_id=r.actor_id
          and n.source_sha256=r.source_sha256 and n.source->>'token'=r.source_token
          and encode(sha256(n.artifact),'hex')=r.generation->>'sha256');
end $$;

create function private.erase_deleted_caption_generation() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  -- The original parent still owns its audit metadata. Only copies derived
  -- from this deleted generation are redacted; unrelated tracks stay intact.
  update private.neural_caption_revisions set artifact=null,cues=null,erased_at=clock_timestamp()
    where generation_job_id=old.id and job_id<>old.id and erased_at is null;
  return old;
end $$;
create trigger erase_deleted_caption_generation before delete on private.neural_media
  for each row execute function private.erase_deleted_caption_generation();

create function private.caption_generation_receipt(p_workspace uuid,p_actor uuid,p_job uuid,p_source jsonb,p_source_sha text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare job private.durable_jobs%rowtype; media private.neural_media%rowtype; document jsonb; format text;
  digest text; generation jsonb;
begin
  select * into job from private.durable_jobs where id=p_job and workspace_id=p_workspace and actor_id=p_actor
    and kind='neural_media' and state='succeeded' for share;
  if not found then raise exception 'Independently completed caption receipt unavailable' using errcode='42501'; end if;
  select * into media from private.neural_media where id=p_job and expires_at>clock_timestamp()
    and route->>'family' in ('speech-caption-srt','speech-caption-vtt') for share;
  if not found or media.artifact is null or media.source is distinct from p_source
    or media.source_sha256 is distinct from p_source_sha or coalesce(p_source_sha,'') !~ '^[a-f0-9]{64}$'
    or media.route->>'workspace' is distinct from p_workspace::text or media.seed<>0
    or media.prompt not in ('captions','captions-long') then
    raise exception 'Exact independently generated source track required' using errcode='42501'; end if;
  digest:=encode(sha256(media.artifact),'hex');
  format:=case media.route->>'family' when 'speech-caption-srt' then 'srt' else 'vtt' end;
  if job.result->>'sha256' is distinct from digest
    or job.result->>'bytes' is distinct from octet_length(media.artifact)::text
    or job.result->>'mime' is distinct from case format when 'srt' then 'application/x-subrip' else 'text/vtt' end
    or job.result->>'model_digest' is distinct from media.route->>'digest'
    or job.result->>'revision' is distinct from media.route->>'revision'
    or job.result->>'device' is distinct from media.route->>'device'
    or job.result->>'seed' is distinct from media.seed::text then
    raise exception 'Generated caption receipt integrity failed' using errcode='42501'; end if;
  if not exists(select 1 from private.vision_sources(p_workspace,p_actor) source where source=p_source) then
    raise exception 'Private generation source revoked' using errcode='42501'; end if;
  perform 1 from storage.objects o where o.bucket_id='thinkframe-media'
    and o.id=(p_source->>'object')::uuid and o.version=p_source->>'version'
    and o.name=p_source->>'path' and o.owner_id=p_actor::text for share;
  if not found then raise exception 'Private generation source version changed' using errcode='42501'; end if;
  document:=private.generated_caption_document(media.artifact,format);
  generation:=jsonb_build_object('job_id',p_job,'source_object',p_source->'object','source_version',p_source->'version',
    'source_token',p_source->'token','source_sha256',p_source_sha,'sha256',digest,
    'receipt_digest',private.graph_media_payload_digest(jsonb_build_object('job_id',p_job,'fence',job.fence,
      'receipt',job.result,'source',media.source,'source_sha256',media.source_sha256,'route',media.route,'prompt',media.prompt,'seed',media.seed)),
    'model',media.route->'model','model_revision',media.route->'revision','model_digest',media.route->'digest',
    'device',media.route->'device','format',format,'bytes',octet_length(media.artifact),
    'language',document->'language','created_at',job.finished_at,'expires_at',media.expires_at);
  return jsonb_build_object('generation',generation,'cues',document->'cues',
    'data',replace(encode(media.artifact,'base64'),E'\n',''));
end $$;

-- Storage uses bytes, not inference tokens. Separate retained-copy attribution
-- prevents normal media settlement from refunding caption revision storage.
alter table private.route_roots add column caption_storage_bytes_reserved bigint not null default 0
  check(caption_storage_bytes_reserved>=0);
with retained as (
  select l.root_id,sum(octet_length(r.artifact))::bigint bytes from private.neural_caption_revisions r
    join private.route_legs l on l.id=r.job_id group by l.root_id
)
update private.route_roots root set caption_storage_bytes_reserved=retained.bytes,
  graph_media_storage_bytes_reserved=root.graph_media_storage_bytes_reserved+retained.bytes
  from retained where root.root_id=retained.root_id;

create function private.caption_storage_reservation() returns trigger
language plpgsql security definer set search_path='' as $$
declare parent uuid; root uuid; difference integer; workspace uuid;
begin
  if tg_op='INSERT' then parent:=new.job_id; difference:=coalesce(octet_length(new.artifact),0);
  elsif tg_op='DELETE' then parent:=old.job_id; difference:=-coalesce(octet_length(old.artifact),0);
  else parent:=new.job_id; difference:=coalesce(octet_length(new.artifact),0)-coalesce(octet_length(old.artifact),0);
  end if;
  if difference>0 then
    select workspace_id into strict workspace from private.durable_jobs where id=parent;
    perform private.refresh_workspace_entitlements(workspace);
    if not private.workspace_feature_allowed(workspace,'media') then
      raise exception 'Workspace media revision entitlement unavailable' using errcode='42501'; end if;
  end if;
  if difference<>0 then
    select root_id into root from private.route_legs where id=parent;
    if root is not null and exists(select 1 from private.route_roots where root_id=root) then
      update private.route_roots set caption_storage_bytes_reserved=caption_storage_bytes_reserved+difference,
        graph_media_storage_bytes_reserved=graph_media_storage_bytes_reserved+difference
        where root_id=root and caption_storage_bytes_reserved+difference>=0 and graph_media_storage_bytes_reserved+difference>=0
          and (difference<0 or (not graph_media_history_uncertain
            and graph_media_storage_bytes_reserved+difference<=graph_media_storage_bytes_limit));
      if not found then raise exception 'Caption storage ceiling or retained settlement conflict' using errcode='55000'; end if;
    end if;
  end if;
  if tg_op='DELETE' then return old; else return new; end if;
end $$;
create trigger caption_storage_reservation before insert or update or delete on private.neural_caption_revisions
  for each row execute function private.caption_storage_reservation();

create function private.caption_revision_summary(p_row private.neural_caption_revisions) returns jsonb
language sql immutable set search_path='' as $$
  select jsonb_build_object('revision',p_row.revision,'sha256',p_row.sha256,
    'mime',case p_row.format when 'srt' then 'application/x-subrip' else 'text/vtt' end,
    'bytes',coalesce(octet_length(p_row.artifact),0),'origin',p_row.origin,'language',p_row.language,
    'language_origin',case when p_row.language is null then 'unspecified'
      when p_row.origin='generated' then 'model_reported' else 'user_supplied' end,
    'created_at',p_row.created_at,'timing_revision',p_row.timing_revision,'generation',p_row.generation,
    'available',p_row.erased_at is null,'erased_at',p_row.erased_at)
$$;
revoke all on function private.caption_request_history_immutable(),private.erase_caption_generation_payloads(uuid),
  private.erase_deleted_caption_generation(),private.caption_generation_receipt(uuid,uuid,uuid,jsonb,text),
  private.caption_revision_summary(private.neural_caption_revisions),private.caption_storage_reservation()
  from public,anon,authenticated,service_role;

create or replace function private.caption_revisions_impl(p_workspace uuid,p_job uuid,p_action text,
  p_revision integer,p_payload jsonb,p_consent boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid:=auth.uid(); job private.durable_jobs%rowtype; media private.neural_media%rowtype;
  head private.neural_caption_heads%rowtype; saved private.neural_caption_revisions%rowtype;
  current_version integer:=0; latest integer:=0; requested integer; original_format text; original_sha text;
  head_sha text; document jsonb; summary jsonb; history jsonb; selected jsonb; source_current boolean;
  original_language text; edit jsonb; base_cue jsonb; cues jsonb:='[]'::jsonb; ordinal integer:=0;
  content bytea; format text; language text; expected integer;
  timing_revision integer:=0; generation jsonb; base_document jsonb; generation_receipt jsonb;
begin
  if actor is null or p_workspace is null or p_job is null
    or not private.job_actor_allowed(p_workspace,actor)
    or p_action is null or p_action not in ('history','read','append','erase')
    or p_consent is distinct from (p_action in ('append','erase'))
    or (p_revision is not null and (p_action<>'read' or p_revision not between 0 and 64))
    or (p_action in ('history','read') and p_payload is not null) then
    raise exception 'Forbidden caption operation' using errcode='42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended('caption-revisions:'||p_job::text,0));
  select * into job from private.durable_jobs where id=p_job and workspace_id=p_workspace
    and actor_id=actor and kind='neural_media' and state='succeeded' for share;
  if not found then raise exception 'Unavailable captions' using errcode='42501'; end if;
  select * into media from private.neural_media where id=p_job and expires_at>clock_timestamp()
    and route->>'family' in ('speech-caption-srt','speech-caption-vtt') for share;
  if not found or media.artifact is null or media.source is null
    or coalesce(media.source_sha256,'') !~ '^[0-9a-f]{64}$'
    or coalesce(media.source->>'token','') !~ '^[0-9a-f]{64}$' then
    raise exception 'Unavailable captions' using errcode='42501'; end if;
  original_format:=case media.route->>'family' when 'speech-caption-srt' then 'srt' else 'vtt' end;
  original_sha:=encode(sha256(media.artifact),'hex');
  if job.result->>'sha256' is distinct from original_sha
    or job.result->>'bytes' is distinct from octet_length(media.artifact)::text
    or job.result->>'mime' is distinct from case original_format when 'srt' then 'application/x-subrip' else 'text/vtt' end
    or job.result->>'model_digest' is distinct from media.route->>'digest'
    or job.result->>'revision' is distinct from media.route->>'revision'
    or job.result->>'device' is distinct from media.route->>'device'
    or job.result->>'seed' is distinct from media.seed::text
    or media.route->>'workspace' is distinct from p_workspace::text then
    raise exception 'Invalid generated receipt' using errcode='42501'; end if;
  source_current:=exists(select from private.vision_sources(p_workspace,actor) x where x=media.source);
  if source_current then
    perform 1 from storage.objects o where o.bucket_id='thinkframe-media'
      and o.id=(media.source->>'object')::uuid and o.version=media.source->>'version'
      and o.name=media.source->>'path' and o.owner_id=actor::text for share;
    source_current:=found;
  end if;
  -- Metadata-only history provides the current erase fence after source
  -- revocation. Neither history nor erasure can release revoked cue bytes.
  if not source_current and p_action in ('read','append') then
    raise exception 'Caption source unavailable' using errcode='42501'; end if;
  perform private.erase_caption_generation_payloads(p_job);
  document:=private.generated_caption_document(media.artifact,original_format);
  base_document:=document;
  original_language:=document->>'language';
  select * into head from private.neural_caption_heads where job_id=p_job for update;
  if found then current_version:=head.version; latest:=head.head_revision; end if;
  head_sha:=original_sha;
  if latest>0 then
    select * into saved from private.neural_caption_revisions where job_id=p_job and revision=latest;
    if not found or (saved.actor_id,saved.workspace_id,saved.generated_sha256,saved.source_token,saved.source_sha256)
      is distinct from (actor,p_workspace,original_sha,media.source->>'token',media.source_sha256) then
      raise exception 'Invalid caption history binding' using errcode='42501'; end if;
    head_sha:=saved.sha256; timing_revision:=saved.timing_revision; generation:=saved.generation;
    if p_action='append' then
      if saved.erased_at is not null then raise exception 'Current generated timing track was erased' using errcode='42501'; end if;
      if saved.generation_job_id is not null then
        generation_receipt:=private.caption_generation_receipt(p_workspace,actor,saved.generation_job_id,media.source,media.source_sha256);
        if generation_receipt->'generation' is distinct from saved.generation then
          raise exception 'Generated timing receipt changed' using errcode='23505'; end if;
      end if;
      base_document:=jsonb_build_object('cues',saved.cues);
    end if;
  end if;

  if p_action in ('append','erase') then
    if jsonb_typeof(p_payload) is distinct from 'object' or octet_length(p_payload::text)>131072
      or not (p_payload ?& array['expected_version','expected_sha256'])
      or jsonb_typeof(p_payload->'expected_version') is distinct from 'number'
      or coalesce(p_payload->>'expected_version','') !~ '^(0|[1-9][0-9]?)$'
      or jsonb_typeof(p_payload->'expected_sha256') is distinct from 'string'
      or coalesce(p_payload->>'expected_sha256','') !~ '^[0-9a-f]{64}$' then
      raise exception 'Invalid caption change binding' using errcode='22023'; end if;
    expected:=(p_payload->>'expected_version')::integer;
    if expected<>current_version or p_payload->>'expected_sha256' is distinct from head_sha then
      raise exception 'Caption history changed' using errcode='23505'; end if;
  end if;
  if p_action='append' then
    -- Keep version 64 available for a final explicit erasure at the edit limit.
    if current_version>=63 then raise exception 'Caption revision limit' using errcode='22023'; end if;
    if coalesce(p_payload->'expected_timing_revision','0'::jsonb) is distinct from to_jsonb(timing_revision)
      or (p_payload ? 'expected_timing_revision' and (jsonb_typeof(p_payload->'expected_timing_revision') is distinct from 'number'
        or coalesce(p_payload->>'expected_timing_revision','') !~ '^(0|[1-9][0-9]?)$'))
      or (p_payload-array['expected_version','expected_sha256','expected_timing_revision','format','language','edits','data','sha256'])<>'{}'::jsonb
      or not (p_payload ?& array['format','language','edits','data','sha256'])
      or jsonb_typeof(p_payload->'format') is distinct from 'string'
      or coalesce(p_payload->>'format','') not in ('srt','vtt')
      or jsonb_typeof(p_payload->'language') not in ('null','string')
      or ((p_payload->>'language') is not null and (p_payload->>'language') !~ '^[A-Za-z]{2,8}(-[A-Za-z0-9]{1,8}){0,3}$')
      or jsonb_typeof(p_payload->'edits') is distinct from 'array'
      or jsonb_array_length(p_payload->'edits')<>jsonb_array_length(base_document->'cues')
      or jsonb_typeof(p_payload->'data') is distinct from 'string'
      or length(p_payload->>'data')>21848
      or jsonb_typeof(p_payload->'sha256') is distinct from 'string'
      or coalesce(p_payload->>'sha256','') !~ '^[0-9a-f]{64}$' then
      raise exception 'Invalid caption edit' using errcode='22023'; end if;
    for edit in select value from jsonb_array_elements(p_payload->'edits') loop
      ordinal:=ordinal+1;
      if jsonb_typeof(edit) is distinct from 'object' or (edit-array['ordinal','text'])<>'{}'::jsonb
        or not (edit ?& array['ordinal','text'])
        or jsonb_typeof(edit->'ordinal') is distinct from 'number'
        or edit->>'ordinal' is distinct from ordinal::text
        or jsonb_typeof(edit->'text') is distinct from 'string'
        or private.caption_text_allowed(edit->>'text') is distinct from true then
        raise exception 'Invalid caption text edit' using errcode='22023'; end if;
      base_cue:=base_document->'cues'->(ordinal-1);
      cues:=cues||jsonb_build_array(jsonb_set(base_cue,'{text}',edit->'text',false));
    end loop;
    format:=p_payload->>'format'; language:=p_payload->>'language';
    content:=private.caption_bytes(cues,format,language,'user_edited');
    if replace(encode(content,'base64'),E'\n','') is distinct from p_payload->>'data'
      or encode(sha256(content),'hex') is distinct from p_payload->>'sha256' then
      raise exception 'Caption artifact differs from reviewed text and fixed timing' using errcode='22023'; end if;
    insert into private.neural_caption_revisions(job_id,revision,previous_revision,previous_sha256,
      generated_sha256,source_token,source_sha256,workspace_id,actor_id,format,language,cues,artifact,sha256,
      origin,timing_revision,generation_job_id,generation)
    values(p_job,current_version+1,latest,head_sha,original_sha,media.source->>'token',media.source_sha256,
      p_workspace,actor,format,language,cues,content,encode(sha256(content),'hex'),
      'user_edited',timing_revision,(generation->>'job_id')::uuid,generation);
    current_version:=current_version+1; latest:=current_version; head_sha:=encode(sha256(content),'hex');
    insert into private.neural_caption_heads(job_id,version,head_revision)
      values(p_job,current_version,latest) on conflict(job_id) do update
      set version=excluded.version,head_revision=excluded.head_revision,updated_at=clock_timestamp();
  elsif p_action='erase' then
    if (p_payload-array['expected_version','expected_sha256'])<>'{}'::jsonb then
      raise exception 'Unexpected erasure content' using errcode='22023'; end if;
    if latest>0 then
      delete from private.neural_caption_revisions where job_id=p_job;
      current_version:=current_version+1; latest:=0; head_sha:=original_sha;
      update private.neural_caption_heads h set version=current_version,
        head_revision=0,erased_at=clock_timestamp(),updated_at=clock_timestamp() where h.job_id=p_job;
    end if;
  end if;

  summary:=jsonb_build_object('revision',0,'sha256',original_sha,
    'mime',case original_format when 'srt' then 'application/x-subrip' else 'text/vtt' end,
    'bytes',octet_length(media.artifact),'origin','generated','language',original_language,
    'language_origin',case when original_language is null then 'unspecified' else 'model_reported' end,
    'created_at',job.finished_at,'timing_revision',0,'generation',null,'available',true,'erased_at',null);
  history:=jsonb_build_array(summary)||(select coalesce(jsonb_agg(private.caption_revision_summary(r)
    order by r.revision),'[]'::jsonb) from private.neural_caption_revisions r where r.job_id=p_job);
  if p_action<>'history' and source_current then
    requested:=case when p_action='read' then coalesce(p_revision,latest) else latest end;
    if requested=0 then
      selected:=summary||jsonb_build_object('cues',document->'cues',
        'data',replace(encode(media.artifact,'base64'),E'\n',''));
    else
      select * into saved from private.neural_caption_revisions where job_id=p_job and revision=requested;
      if not found or saved.erased_at is not null then
        raise exception 'Caption revision unavailable or erased' using errcode='42501'; end if;
      if saved.generation_job_id is not null then
        generation_receipt:=private.caption_generation_receipt(p_workspace,actor,saved.generation_job_id,media.source,media.source_sha256);
        if generation_receipt->'generation' is distinct from saved.generation then
          raise exception 'Generated revision receipt changed' using errcode='23505'; end if;
      end if;
      select value into selected from jsonb_array_elements(history) where (value->>'revision')::integer=requested;
      selected:=selected||jsonb_build_object('cues',saved.cues,
        'data',replace(encode(saved.artifact,'base64'),E'\n',''));
    end if;
  end if;
  if media.expires_at<=clock_timestamp() or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Caption access expired' using errcode='42501'; end if;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'job_id',p_job,
    'source_token',media.source->>'token','source_sha256',media.source_sha256,
    'generated_sha256',original_sha,'expires_at',least(media.expires_at,
      coalesce((selected#>>'{generation,expires_at}')::timestamptz,media.expires_at)),'version',current_version,
    'head_revision',latest,'head_sha256',head_sha,'history',history,'selected',selected);
end $$;

create function public.caption_regeneration_candidates(p_workspace uuid,p_job uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); snapshot jsonb; parent private.neural_media%rowtype;
  candidate record; receipt jsonb; candidates jsonb:='[]'::jsonb;
begin
  snapshot:=private.caption_revisions_impl(p_workspace,p_job,'read',0,null,false);
  select * into strict parent from private.neural_media where id=p_job;
  for candidate in select n.id from private.neural_media n join private.durable_jobs q on q.id=n.id
    where q.workspace_id=p_workspace and q.actor_id=actor and q.kind='neural_media' and q.state='succeeded'
      and n.id<>p_job and n.expires_at>clock_timestamp() and n.artifact is not null
      and n.route->>'family' in ('speech-caption-srt','speech-caption-vtt')
      and n.source=parent.source and n.source_sha256=parent.source_sha256
    order by q.finished_at desc,q.id limit 20 loop
    begin
      receipt:=private.caption_generation_receipt(p_workspace,actor,candidate.id,parent.source,parent.source_sha256);
      candidates:=candidates||jsonb_build_array(receipt->'generation');
    exception when sqlstate '42501' or sqlstate '22023' then
      -- An expired, revoked or corrupt candidate cannot suppress other valid
      -- independently completed tracks or manufacture a replacement result.
      continue;
    end;
  end loop;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'job_id',p_job,
    'source_object',parent.source->'object','source_version',parent.source->'version',
    'source_token',parent.source->'token','source_sha256',parent.source_sha256,
    'generated_sha256',snapshot->'generated_sha256','version',snapshot->'version',
    'head_revision',snapshot->'head_revision','head_sha256',snapshot->'head_sha256',
    'expires_at',parent.expires_at,'candidates',candidates);
end $$;

create function private.review_caption_generation(p_workspace uuid,p_job uuid,p_candidate uuid,p_request_id uuid,
  p_expected_version integer,p_expected_sha256 text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); snapshot jsonb; parent private.neural_media%rowtype;
  candidate jsonb; contract jsonb; deadline timestamptz;
begin
  if p_candidate is null or p_candidate=p_job or p_request_id is null or p_request_id in (p_job,p_candidate)
    or p_expected_version is null or p_expected_version not between 0 and 62
    or coalesce(p_expected_sha256,'') !~ '^[a-f0-9]{64}$' then
    raise exception 'Exact parent and independent generated receipt review required' using errcode='22023'; end if;
  snapshot:=private.caption_revisions_impl(p_workspace,p_job,'read',0,null,false);
  if snapshot->'version' is distinct from to_jsonb(p_expected_version)
    or snapshot->>'head_sha256' is distinct from p_expected_sha256 then
    raise exception 'Caption head changed; review the new revision' using errcode='23505'; end if;
  if not private.workspace_feature_allowed(p_workspace,'media') then
    raise exception 'Workspace media revision entitlement unavailable' using errcode='42501'; end if;
  select * into strict parent from private.neural_media where id=p_job;
  candidate:=private.caption_generation_receipt(p_workspace,actor,p_candidate,parent.source,parent.source_sha256);
  deadline:=least(parent.expires_at,(candidate#>>'{generation,expires_at}')::timestamptz);
  if deadline<=clock_timestamp() then raise exception 'Caption generation review expired' using errcode='42501'; end if;
  contract:=jsonb_build_object('schema','thinkframe.caption-regeneration-review.v1','workspace_id',p_workspace,
    'actor_id',actor,'job_id',p_job,'request_id',p_request_id,'expected_version',p_expected_version,
    'expected_head_revision',snapshot->'head_revision','expected_sha256',p_expected_sha256,
    'generated_sha256',snapshot->'generated_sha256','expires_at',deadline,'candidate',candidate->'generation');
  return jsonb_build_object('contract',contract,'cues',candidate->'cues','data',candidate->'data',
    'decision_digest',private.graph_media_payload_digest(contract));
end $$;

create function public.review_caption_regeneration(p_workspace uuid,p_job uuid,p_candidate uuid,p_request_id uuid,
  p_expected_version integer,p_expected_sha256 text)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
  return private.review_caption_generation(p_workspace,p_job,p_candidate,p_request_id,p_expected_version,p_expected_sha256);
end $$;

create function private.caption_adoption_view(p_workspace uuid,p_job uuid,p_receipt jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare snapshot jsonb; available boolean; actor uuid:=auth.uid();
begin
  snapshot:=private.caption_revisions_impl(p_workspace,p_job,'history',null,null,false);
  begin
    snapshot:=private.caption_revisions_impl(p_workspace,p_job,'read',null,null,false);
  exception when sqlstate '42501' then
    -- Accepted adoption is historical. An erased current track or revoked
    -- private source may still expose metadata, never reconstructed cue bytes.
    null;
  end;
  select exists(select 1 from jsonb_array_elements(snapshot->'history') entry
    where entry->'revision'=p_receipt->'revision' and entry->'sha256'=p_receipt->'sha256'
      and entry->>'origin'='generated' and entry->'available'='true'::jsonb) into available;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'job_id',p_job,
    'adoption',(p_receipt-'expected_sha256')||jsonb_build_object('available',available),'captions',snapshot);
end $$;

create function public.adopt_caption_regeneration(p_workspace uuid,p_job uuid,p_candidate uuid,p_request_id uuid,
  p_expected_version integer,p_expected_sha256 text,p_decision_digest text,p_consent boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); snapshot jsonb; review jsonb; contract jsonb; generation jsonb;
  prior jsonb; receipt jsonb; parent private.neural_media%rowtype; content bytea; next_revision integer;
begin
  if actor is null or p_request_id is null or p_candidate is null or p_candidate=p_job
    or p_consent is distinct from true or coalesce(p_decision_digest,'') !~ '^[a-f0-9]{64}$' then
    raise exception 'Explicit independently reviewed caption adoption required' using errcode='42501'; end if;
  snapshot:=private.caption_revisions_impl(p_workspace,p_job,'history',null,null,false);
  select entry into prior from private.neural_caption_heads h,lateral jsonb_array_elements(h.regeneration_requests) entry
    where h.job_id=p_job and entry->>'request_id'=p_request_id::text;
  if prior is not null then
    if prior->>'decision_digest' is distinct from p_decision_digest or prior->>'candidate_job_id' is distinct from p_candidate::text
      or (prior->>'revision')::integer-1 is distinct from p_expected_version
      or prior->>'expected_sha256' is distinct from p_expected_sha256 then
      raise exception 'Caption adoption request identity conflict' using errcode='23505'; end if;
    return private.caption_adoption_view(p_workspace,p_job,prior);
  end if;
  review:=private.review_caption_generation(p_workspace,p_job,p_candidate,p_request_id,p_expected_version,p_expected_sha256);
  if review->>'decision_digest' is distinct from p_decision_digest then
    raise exception 'Generated caption review changed; renewed approval required' using errcode='23505'; end if;
  contract:=review->'contract'; generation:=contract->'candidate';
  next_revision:=p_expected_version+1;
  select * into strict parent from private.neural_media where id=p_job;
  content:=decode(review->>'data','base64');
  if content is distinct from private.caption_bytes(review->'cues',generation->>'format',generation->>'language','generated')
    or encode(sha256(content),'hex') is distinct from generation->>'sha256' then
    raise exception 'Generated artifact does not match its released timing receipt' using errcode='23505'; end if;
  insert into private.neural_caption_revisions(job_id,revision,previous_revision,previous_sha256,generated_sha256,
    source_token,source_sha256,workspace_id,actor_id,format,language,cues,artifact,sha256,
    origin,timing_revision,generation_job_id,generation)
    values(p_job,next_revision,(contract->>'expected_head_revision')::integer,p_expected_sha256,
      contract->>'generated_sha256',parent.source->>'token',parent.source_sha256,p_workspace,actor,
      generation->>'format',generation->>'language',review->'cues',content,generation->>'sha256',
      'generated',next_revision,p_candidate,generation);
  receipt:=jsonb_build_object('request_id',p_request_id,'decision_digest',p_decision_digest,'candidate_job_id',p_candidate,
    'revision',next_revision,'sha256',generation->>'sha256','expected_sha256',p_expected_sha256,'created_at',clock_timestamp());
  insert into private.neural_caption_heads(job_id,version,head_revision,regeneration_requests)
    values(p_job,next_revision,next_revision,jsonb_build_array(receipt)) on conflict(job_id) do update
    set version=excluded.version,head_revision=excluded.head_revision,updated_at=clock_timestamp(),
      regeneration_requests=neural_caption_heads.regeneration_requests||excluded.regeneration_requests;
  return private.caption_adoption_view(p_workspace,p_job,receipt);
end $$;

revoke all on function private.review_caption_generation(uuid,uuid,uuid,uuid,integer,text),
  private.caption_adoption_view(uuid,uuid,jsonb),
  public.caption_regeneration_candidates(uuid,uuid),public.review_caption_regeneration(uuid,uuid,uuid,uuid,integer,text),
  public.adopt_caption_regeneration(uuid,uuid,uuid,uuid,integer,text,text,boolean)
  from public,anon,authenticated,service_role;
grant execute on function public.caption_regeneration_candidates(uuid,uuid),
  public.review_caption_regeneration(uuid,uuid,uuid,uuid,integer,text),
  public.adopt_caption_regeneration(uuid,uuid,uuid,uuid,integer,text,text,boolean) to authenticated;

-- Complete caption-copy totals are counted before the existing512-record detail bound.
create or replace function public.read_graph_resource_usage(p_workspace uuid,p_root uuid)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare actor uuid:=auth.uid(); tree private.route_roots%rowtype; job record; row record; item jsonb;
  lines jsonb:='[]'::jsonb; totals jsonb; limits jsonb; stamp timestamptz:=clock_timestamp();
  node text; reserved bigint; observed bigint; local_budget private.local_prompt_budgets%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor) then raise exception 'Forbidden' using errcode='42501'; end if;
  select r.* into tree from private.route_roots r join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=actor;
  if not found then raise exception 'Objective resources unavailable' using errcode='42501'; end if;
  perform private.reconcile_graph_media_holds(p_root);
  select * into tree from private.route_roots where root_id=p_root;
  for job in select j.*,coalesce(l.graph_node,g.objective_node) as graph_node
      from private.durable_jobs j left join private.route_legs l on l.id=j.id
      left join private.gemini_chat_runs g on g.id=j.id
      where j.workspace_id=p_workspace and j.actor_id=actor and (l.root_id=p_root or g.objective_root_id in
        (select id from private.route_legs where root_id=p_root)) order by j.created_at,j.id loop
    node:=coalesce(job.graph_node,case when job.id=p_root then 'planner' else 'route' end);
    lines:=lines||jsonb_build_array(private.graph_resource_line('queue:'||job.id,job.id,node,'queue_occupancy','slots',
      'durable_job',case when job.state='queued' then 1 else 0 end,
      case when job.state='queued' then 1 else 0 end,job.state,job.attempt,job.fence));
    if job.state='queued' then
      lines:=lines||jsonb_build_array(private.graph_resource_line('queue_wait:'||job.id,job.id,node,'queue_wait','milliseconds',
        'database_clock',null,greatest(0,floor(extract(epoch from stamp-greatest(job.available_at,job.created_at))*1000))::bigint,
        'waiting',job.attempt,job.fence));
    end if;
    for row in select pr.* from private.local_prompt_reservations pr where pr.run_id=job.id order by pr.node loop
      lines:=lines||jsonb_build_array(
        private.graph_resource_line('local_input:'||job.id||':'||row.node,job.id,node,'local_input','tokens',
          'tokenizer_reservation',row.input_tokens,case when row.dispatch_state='settled' then row.input_tokens end,row.dispatch_state,
          null,row.fence,row.route->>'device_identity',row.prompt_digest),
        private.graph_resource_line('local_output:'||job.id||':'||row.node,job.id,node,'local_output','tokens',
          'tokenizer_reservation',row.output_tokens,row.actual_output_tokens,row.dispatch_state,
          null,row.fence,row.route->>'device_identity',row.prompt_digest));
    end loop;
    for row in select q.* from public.ai_free_quota_reservations q where q.request_id=job.id
      and q.workspace_id=p_workspace and q.user_id=actor loop
      select case when count(*)=4 and min(token_ceiling)=max(token_ceiling) then min(token_ceiling) end into reserved
        from private.ai_scoped_quota_charges where request_id=job.id;
      lines:=lines||jsonb_build_array(
        private.graph_resource_line('gemini_total:'||job.id,job.id,node,'gemini_total','tokens','provider_usage',
          reserved,row.total_tokens,row.execution_state,job.attempt,job.fence,null,
          (select evidence_sha256 from private.gemini_zero_cost_receipts receipt
            where receipt.id=row.reconciliation_id and receipt.request_id=job.id
              and receipt.account_id=row.account_id and receipt.credential_id=row.credential_id
              and row.execution_state='settled' and row.cost_status='zero_verified'
              and (receipt.input_tokens,receipt.output_tokens,receipt.total_tokens)=
                (row.input_tokens,row.output_tokens,row.total_tokens))),
        private.graph_resource_line('gemini_input:'||job.id,job.id,node,'gemini_input','tokens','provider_usage',
          null,row.input_tokens,row.execution_state,job.attempt,job.fence),
        private.graph_resource_line('gemini_output:'||job.id,job.id,node,'gemini_output','tokens','provider_usage',
          null,row.output_tokens,row.execution_state,job.attempt,job.fence),
        private.graph_resource_line('external_effect:'||job.id,job.id,node,'unresolved_external_effects','effects','provider_lifecycle',
          case when row.execution_state in ('reserved','claimed','ambiguous') then 1 else 0 end,
          case when row.execution_state='ambiguous' or job.state='reconciliation_required' then 1 else 0 end,row.execution_state,
          job.attempt,job.fence));
    end loop;
    for row in select * from private.compute_intervals where job_id=job.id order by fence loop
      observed:=greatest(0,floor(extract(epoch from least(stamp,coalesce(row.closed,row.reserved_until))-row.started)*1000))::bigint;
      lines:=lines||jsonb_build_array(private.graph_resource_line('compute:'||job.id||':'||row.fence,job.id,node,
        case when row.device_class='cuda' then 'gpu_allocation' else 'cpu_allocation' end,'milliseconds','compute_lease',
        greatest(0,floor(extract(epoch from row.reserved_until-row.started)*1000))::bigint,observed,
        coalesce(row.outcome,case when row.reserved_until>stamp then 'occupied' else 'lease_expired' end),
        null,row.fence,row.device_identity,row.route_identity));
    end loop;
    for row in select * from private.durable_attempt_resources where job_id=job.id order by fence loop
      lines:=lines||jsonb_build_array(
        private.graph_resource_line('worker:'||job.id||':'||row.fence,job.id,node,
          case job.kind when 'neural_media' then 'media_processing' when 'workflow_run' then 'tool_workflow_processing'
            else 'worker_processing' end,'milliseconds','worker_monotonic_clock',null,row.worker_elapsed_ms,
          coalesce(row.outcome,'running'),row.attempt,row.fence,null,row.receipt_digest),
        private.graph_resource_line('attempt_queue:'||job.id||':'||row.fence,job.id,node,'queue_wait','milliseconds','database_clock',
          null,greatest(0,floor(extract(epoch from row.started_at-row.queued_at)*1000))::bigint,
          'observed',row.attempt,row.fence));
    end loop;
    if job.kind='workflow_run' then
      for item in select value from private.tool_workflow_runs w,lateral jsonb_array_elements(w.plan)
        where w.id=job.id loop
        if item->>'tool'='graph_advance' then continue; end if;
        observed:=case when job.state='succeeded' and job.result->'nodes' ? (item->>'id')
            and job.result->'nodes'->(item->>'id')->>'skipped' is distinct from 'true' then 1
          when job.state='succeeded' and job.result->'nodes'->(item->>'id')->>'skipped'='true' then 0 else null end;
        lines:=lines||jsonb_build_array(private.graph_resource_line('operation:'||job.id||':'||(item->>'id'),job.id,node,
          'workflow_node_completion',
          'operations','workflow_receipt',1,observed,job.state,job.attempt,job.fence));
      end loop;
      for row in select wr.* from private.workflow_operation_resources wr where wr.job_id=job.id order by wr.fence,wr.node loop
        lines:=lines||jsonb_build_array(
          private.graph_resource_line('operation_attempt:'||job.id||':'||row.fence||':'||row.node,job.id,node,
            case when row.tool='knowledge_search' then 'knowledge_attempts' else 'tool_attempts' end,
            'operations','worker_monotonic_clock',null,1,row.outcome,row.attempt,row.fence,null,row.receipt_digest),
          private.graph_resource_line('operation_response:'||job.id||':'||row.fence||':'||row.node,job.id,node,
            case when row.tool='knowledge_search' then 'knowledge_retrieval' else 'tool_invocations' end,
            'operations','workflow_receipt',null,case when row.response_received then 1 else null end,
            row.outcome,row.attempt,row.fence,null,row.receipt_digest),
          private.graph_resource_line('operation_duration:'||job.id||':'||row.fence||':'||row.node,job.id,node,
            case when row.tool='knowledge_search' then 'knowledge_operation_duration' else 'tool_operation_duration' end,
            'milliseconds','worker_monotonic_clock',null,row.elapsed_ms,row.outcome,
            row.attempt,row.fence,null,row.receipt_digest));
      end loop;
    end if;
    for row in select n.*,encode(sha256(n.artifact),'hex') as artifact_digest from private.neural_media n
      where n.id=job.id loop
      lines:=lines||jsonb_build_array(private.graph_resource_line('storage:'||job.id,job.id,node,'media_storage','bytes','private_artifact',
        null,case when row.artifact is not null and job.result->>'sha256'=row.artifact_digest
          then octet_length(row.artifact) else null end,
        case when row.artifact is not null and job.result->>'sha256'=row.artifact_digest then 'retained' else 'unpublished' end,job.attempt,job.fence,
        coalesce(row.route->>'device_identity',row.route->>'device'),row.artifact_digest));
    end loop;
    for row in select * from private.route_legs where id=job.id and media_reservation_state<>'none' loop
      lines:=lines||jsonb_build_array(
        private.graph_resource_line('media_wall:'||job.id,job.id,node,'media_generation_wall','milliseconds','execution_ceiling',
          row.media_wall_seconds_reserved*1000,null,row.media_reservation_state,job.attempt,row.media_settlement_fence,
          null,row.media_receipt_sha256),
        private.graph_resource_line('media_cpu:'||job.id,job.id,node,'media_cpu_budget','milliseconds','execution_ceiling',
          row.media_cpu_seconds_reserved*1000,null,row.media_reservation_state,job.attempt,row.media_settlement_fence,
          null,row.media_receipt_sha256));
    end loop;
    -- Chunk ceilings are admitted before each invocation. Observed request
    -- wall time is separate from CPU ceilings and from process-release proof.
    -- No lock, elapsed duration or reservation is a hardware utilization sample.
    for row in select a.*,n.route from private.neural_media_chunk_attempts a
      join private.neural_media n on n.id=a.job_id where a.job_id=job.id order by a.ordinal,a.attempt loop
      lines:=lines||jsonb_build_array(
        private.graph_resource_line('chunk_wall:'||row.id,job.id,node,'media_chunk_wall','milliseconds','execution_ceiling',
          row.wall_seconds_reserved*1000,null,
          case when row.process_released_at is null then 'process_unconfirmed' else 'process_released' end,
          row.attempt,row.fence,coalesce(row.route->>'device_identity',row.route->>'device'),row.sha256),
        private.graph_resource_line('chunk_cpu:'||row.id,job.id,node,'media_chunk_cpu','milliseconds','execution_ceiling',
          row.cpu_seconds_reserved*1000,null,
          case when row.process_released_at is null then 'process_unconfirmed' else 'process_released' end,
          row.attempt,row.fence,coalesce(row.route->>'device_identity',row.route->>'device'),row.sha256),
        private.graph_resource_line('chunk_duration:'||row.id,job.id,node,'media_chunk_duration','milliseconds','worker_monotonic_clock',
          null,row.elapsed_ms,row.state,row.attempt,row.fence,
          coalesce(row.route->>'device_identity',row.route->>'device'),row.sha256),
        private.graph_resource_line('chunk_storage:'||row.id,job.id,node,'media_checkpoint_storage','bytes','private_artifact',
          null,octet_length(row.artifact),case when row.state='published' then 'retained' else 'unpublished' end,
          row.attempt,row.fence,coalesce(row.route->>'device_identity',row.route->>'device'),row.sha256));
    end loop;
    for row in select revision,coalesce(octet_length(artifact),0) as bytes,sha256,erased_at from private.neural_caption_revisions
      where job_id=job.id and workspace_id=p_workspace and actor_id=actor order by revision loop
      lines:=lines||jsonb_build_array(private.graph_resource_line('caption:'||job.id||':'||row.revision,job.id,node,
        'caption_storage','bytes','private_artifact',null,row.bytes,
        case when row.erased_at is null then 'retained' else 'erased' end,null,null,null,row.sha256));
    end loop;
  end loop;
  -- Every actual child reservation stays attributable to its own ledger row.
  -- Coordinator overhead is not a model token or a GPU utilization estimate.
  for row in select j.id,j.state,a.worker_elapsed_ms,a.receipt_digest,a.attempt,a.fence
    from private.tool_workflow_runs w join private.durable_jobs j on j.id=w.id
    left join private.durable_attempt_resources a on a.job_id=j.id
    where j.workspace_id=p_workspace and j.actor_id=actor
      and case when w.plan->0->>'tool'='graph_advance'
        then (w.plan->0->>'input')::jsonb->>'root'=p_root::text else false end
    order by j.created_at,j.id,a.fence loop
    -- Aggregate totals below remain complete; bounded pages are selected only
    -- after summing all retained controller receipts.
    lines:=lines||jsonb_build_array(private.graph_resource_line('controller:'||row.id||':'||coalesce(row.fence,0),
      row.id,'controller','coordination_overhead','milliseconds','worker_monotonic_clock',null,
      row.worker_elapsed_ms,row.state,row.attempt,row.fence,null,row.receipt_digest));
  end loop;
  select coalesce(jsonb_agg(jsonb_build_object('resource',resource,'unit',unit,'basis',basis,'reserved',reserved,
      'observed',observed,'records',records,'unobserved_records',unobserved) order by resource,unit,basis),'[]'::jsonb)
    into totals from (select value->>'resource' resource,value->>'unit' unit,value->>'basis' basis,
      sum((value->>'reserved')::bigint) reserved,sum((value->>'observed')::bigint) observed,
      count(*) records,count(*) filter(where value->>'observed' is null) unobserved
      from jsonb_array_elements(lines) group by 1,2,3) grouped;
  select * into local_budget from private.local_prompt_budgets where root_id=p_root;
  limits:=jsonb_build_array(
    jsonb_build_object('resource','local_input','unit','tokens','ceiling',coalesce(local_budget.input_limit,65536),
      'reserved',coalesce(local_budget.input_reserved,0),'remaining',coalesce(local_budget.input_limit-local_budget.input_reserved,65536)),
    jsonb_build_object('resource','local_output','unit','tokens','ceiling',coalesce(local_budget.output_limit,5120),
      'reserved',greatest(tree.local_output_reserved,coalesce(local_budget.output_reserved,0)),
      'remaining',greatest(0,coalesce(local_budget.output_limit,5120)-greatest(tree.local_output_reserved,coalesce(local_budget.output_reserved,0)))),
    jsonb_build_object('resource','gemini_total','unit','tokens','ceiling',tree.hosted_limit,'reserved',tree.hosted_reserved,
      'remaining',greatest(0,tree.hosted_limit-tree.hosted_reserved)),
    jsonb_build_object('resource','media_requests','unit','operations','ceiling',tree.graph_media_request_limit,
      'reserved',tree.graph_media_requests_reserved,'remaining',greatest(0,tree.graph_media_request_limit-tree.graph_media_requests_reserved)),
    jsonb_build_object('resource','media_generation_wall','unit','milliseconds','ceiling',tree.graph_media_wall_seconds_limit*1000,
      'reserved',tree.graph_media_wall_seconds_reserved*1000,'remaining',greatest(0,tree.graph_media_wall_seconds_limit-tree.graph_media_wall_seconds_reserved)*1000),
    jsonb_build_object('resource','media_cpu_budget','unit','milliseconds','ceiling',tree.graph_media_cpu_seconds_limit*1000,
      'reserved',tree.graph_media_cpu_seconds_reserved*1000,'remaining',greatest(0,tree.graph_media_cpu_seconds_limit-tree.graph_media_cpu_seconds_reserved)*1000),
    jsonb_build_object('resource','media_storage','unit','bytes','ceiling',tree.graph_media_storage_bytes_limit,
      'reserved',tree.graph_media_storage_bytes_reserved,'remaining',greatest(0,tree.graph_media_storage_bytes_limit-tree.graph_media_storage_bytes_reserved)));
  select jsonb_agg(value||jsonb_build_object(
      'remaining',greatest(0,(value->>'ceiling')::bigint-(value->>'reserved')::bigint),
      'overcommitted',greatest(0,(value->>'reserved')::bigint-(value->>'ceiling')::bigint)) order by ordinal)
    into limits from jsonb_array_elements(limits) with ordinality limit_items(value,ordinal);
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'root_id',p_root,'graph_digest',tree.graph_digest,
    'observed_at',stamp,'budget_revision',tree.resource_budget_revision,
    'budget_digest',private.graph_model_payload_digest(limits),'limits',limits,'totals',totals,'records_total',jsonb_array_length(lines),
    'records',(select coalesce(jsonb_agg(value order by ordinal),'[]'::jsonb) from jsonb_array_elements(lines)
      with ordinality ordered(value,ordinal) where ordinal<=512),
    'records_truncated',jsonb_array_length(lines)>512,
    'history_scope','retained_records','media_history_uncertain',tree.graph_media_history_uncertain,
    'hardware_utilization',null,'hardware_utilization_status','not_reported');
end
$body$;
revoke all on function public.read_graph_resource_usage(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.read_graph_resource_usage(uuid,uuid) to authenticated;


commit;
