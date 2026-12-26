-- Phase 16: immutable, caller-owned text edits of existing generated captions.
-- The original neural artifact is revision zero. No model execution, new queue,
-- timing synthesis, source retention extension or generated-artifact rewrite.
begin;

create table private.neural_caption_heads (
  job_id uuid primary key references private.neural_media(id) on delete cascade,
  version integer not null check(version between 0 and 64),
  head_revision integer not null check(head_revision between 0 and version),
  erased_at timestamptz,
  updated_at timestamptz not null default clock_timestamp()
);
create table private.neural_caption_revisions (
  job_id uuid not null references private.neural_media(id) on delete cascade,
  revision integer not null check(revision between 1 and 63),
  previous_revision integer not null check(previous_revision between 0 and revision-1),
  previous_sha256 text not null check(previous_sha256 ~ '^[0-9a-f]{64}$'),
  generated_sha256 text not null check(generated_sha256 ~ '^[0-9a-f]{64}$'),
  source_token text not null check(source_token ~ '^[0-9a-f]{64}$'),
  source_sha256 text not null check(source_sha256 ~ '^[0-9a-f]{64}$'),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  actor_id uuid not null references auth.users(id) on delete cascade,
  format text not null check(format in ('srt','vtt')),
  language text check(language ~ '^[A-Za-z]{2,8}(-[A-Za-z0-9]{1,8}){0,3}$'),
  cues jsonb not null check(jsonb_typeof(cues)='array' and jsonb_array_length(cues) between 1 and 128
    and octet_length(cues::text)<=65536),
  artifact bytea not null check(octet_length(artifact) between 44 and 16384),
  sha256 text not null check(sha256=encode(sha256(artifact),'hex')),
  created_at timestamptz not null default clock_timestamp(),
  primary key(job_id,revision)
);
alter table private.neural_caption_heads enable row level security;
alter table private.neural_caption_heads force row level security;
alter table private.neural_caption_revisions enable row level security;
alter table private.neural_caption_revisions force row level security;
revoke all on private.neural_caption_heads,private.neural_caption_revisions
  from public,anon,authenticated,service_role;

create function private.immutable_caption_revision() returns trigger
language plpgsql set search_path='' as $$
begin
  raise exception 'Caption revisions are immutable' using errcode='42501';
end $$;
create trigger immutable_caption_revision before update on private.neural_caption_revisions
  for each row execute function private.immutable_caption_revision();

create function private.caption_text_allowed(p_text text) returns boolean
language sql immutable set search_path='' as $$
  select p_text is not null and length(btrim(p_text)) between 1 and 384
    and octet_length(p_text)<=384 and p_text !~ '[[:cntrl:]<>&]' and p_text !~ '[^[:print:]]'
    and position('-->' in p_text)=0
    and p_text !~ U&'[\0080-\009f\00a0\00ad\061c\1680\2000-\200f\2028-\202f\205f\2060-\206f\3000\feff\fff9-\fffb]'
$$;

-- This is a commit-time canonical payload guard. Python constructs the user
-- artifact; direct RPC calls must satisfy the same text, time and byte bounds.
create function private.caption_bytes(p_cues jsonb,p_format text,p_language text,p_origin text)
returns bytea language plpgsql immutable set search_path='' as $$
declare
  cue jsonb; ordinal integer:=0; previous_end integer:=0; first_ms integer; last_ms integer;
  lines text[]:='{}'; result bytea; separator text; first_stamp text; last_stamp text;
begin
  if p_format is null or p_format not in ('srt','vtt') or p_origin is null
    or p_origin not in ('generated','user_edited')
    or (p_language is not null and p_language !~ '^[A-Za-z]{2,8}(-[A-Za-z0-9]{1,8}){0,3}$')
    or jsonb_typeof(p_cues) is distinct from 'array'
    or jsonb_array_length(p_cues) not between 1 and 128 or octet_length(p_cues::text)>65536 then
    raise exception 'Invalid caption document' using errcode='22023'; end if;
  separator:=case when p_format='vtt' then '.' else ',' end;
  if p_format='vtt' then
    lines:=array['WEBVTT','',case when p_origin='generated'
      then 'NOTE CTC-derived offsets relative to decoded audio; not verified subtitles.'
      else 'NOTE User-edited captions; original generated timing is preserved.' end,''];
    if p_language is not null then
      lines:=lines||array['NOTE '||case when p_origin='generated' then 'Model tokenizer language: '
        else 'User-supplied language: ' end||p_language,''];
    end if;
  end if;
  for cue in select value from jsonb_array_elements(p_cues) loop
    ordinal:=ordinal+1;
    if jsonb_typeof(cue) is distinct from 'object'
      or (cue-array['ordinal','start_ms','end_ms','text'])<>'{}'::jsonb
      or not (cue ?& array['ordinal','start_ms','end_ms','text'])
      or jsonb_typeof(cue->'ordinal') is distinct from 'number'
      or cue->>'ordinal' is distinct from ordinal::text
      or jsonb_typeof(cue->'start_ms') is distinct from 'number'
      or jsonb_typeof(cue->'end_ms') is distinct from 'number'
      or (cue->>'start_ms') !~ '^(0|[1-9][0-9]{0,4})$'
      or (cue->>'end_ms') !~ '^[1-9][0-9]{0,4}$'
      or jsonb_typeof(cue->'text') is distinct from 'string'
      or private.caption_text_allowed(cue->>'text') is distinct from true then
      raise exception 'Invalid caption cue' using errcode='22023'; end if;
    first_ms:=(cue->>'start_ms')::integer;
    last_ms:=(cue->>'end_ms')::integer;
    if first_ms<previous_end or first_ms>=last_ms or last_ms>20000 then
      raise exception 'Invalid caption timing' using errcode='22023'; end if;
    previous_end:=last_ms;
    first_stamp:='00:00:'||lpad((first_ms/1000)::text,2,'0')||separator||lpad((first_ms%1000)::text,3,'0');
    last_stamp:='00:00:'||lpad((last_ms/1000)::text,2,'0')||separator||lpad((last_ms%1000)::text,3,'0');
    if p_format='srt' then lines:=array_append(lines,ordinal::text); end if;
    lines:=lines||array[first_stamp||' --> '||last_stamp,cue->>'text',''];
  end loop;
  result:=convert_to(array_to_string(lines,E'\n'),'UTF8');
  if octet_length(result)<44 then
    result:=result||convert_to(repeat(E'\n',44-octet_length(result)),'UTF8');
  end if;
  if octet_length(result)>16384 then
    raise exception 'Caption artifact limit' using errcode='22023'; end if;
  return result;
end $$;

-- Parse only this platform's original, receipt-verified generated format. The
-- immutable times originate here, never in a caller's proposed edit payload.
create function private.generated_caption_document(p_artifact bytea,p_format text)
returns jsonb language plpgsql immutable set search_path='' as $$
declare
  document text; blocks text[]; lines text[]; stamps text[]; block_index integer:=1;
  item integer; ordinal integer:=0; first_ms integer; last_ms integer; time_line text;
  cue_text text; language text; cues jsonb:='[]'::jsonb; time_pattern text;
begin
  if p_artifact is null or octet_length(p_artifact) not between 44 and 16384
    or p_format is null or p_format not in ('srt','vtt') then
    raise exception 'Unavailable generated captions' using errcode='22023'; end if;
  document:=convert_from(p_artifact,'UTF8');
  blocks:=regexp_split_to_array(rtrim(document,E'\n'),E'\n\n+');
  if p_format='vtt' then
    if cardinality(blocks)<3 or blocks[1]<>'WEBVTT' or blocks[2]<>
      'NOTE CTC-derived offsets relative to decoded audio; not verified subtitles.' then
      raise exception 'Invalid generated WebVTT' using errcode='22023'; end if;
    block_index:=3;
    if blocks[block_index] like 'NOTE Model tokenizer language: %' then
      language:=substr(blocks[block_index],32);
      if language !~ '^[A-Za-z]{2,8}(-[A-Za-z0-9]{1,8}){0,3}$' then
        raise exception 'Invalid generated language' using errcode='22023'; end if;
      block_index:=block_index+1;
    end if;
  end if;
  time_pattern:='^([0-9]{2}):([0-9]{2}):([0-9]{2})'||case when p_format='srt' then ',' else '[.]' end||
    '([0-9]{3}) --> ([0-9]{2}):([0-9]{2}):([0-9]{2})'||case when p_format='srt' then ',' else '[.]' end||'([0-9]{3})$';
  if cardinality(blocks)-block_index+1 not between 1 and 128 then
    raise exception 'Generated caption count limit' using errcode='22023'; end if;
  for item in block_index..cardinality(blocks) loop
    ordinal:=ordinal+1;
    lines:=string_to_array(blocks[item],E'\n');
    if p_format='srt' then
      if cardinality(lines)<>3 or lines[1] is distinct from ordinal::text then
        raise exception 'Invalid generated SRT' using errcode='22023'; end if;
      time_line:=lines[2]; cue_text:=lines[3];
    else
      if cardinality(lines)<>2 then
        raise exception 'Invalid generated WebVTT cue' using errcode='22023'; end if;
      time_line:=lines[1]; cue_text:=lines[2];
    end if;
    stamps:=regexp_match(time_line,time_pattern);
    if stamps is null or stamps[1]<>'00' or stamps[2]<>'00' or stamps[5]<>'00' or stamps[6]<>'00' then
      raise exception 'Invalid generated cue times' using errcode='22023'; end if;
    first_ms:=stamps[3]::integer*1000+stamps[4]::integer;
    last_ms:=stamps[7]::integer*1000+stamps[8]::integer;
    cues:=cues||jsonb_build_array(jsonb_build_object('ordinal',ordinal,'start_ms',first_ms,
      'end_ms',last_ms,'text',cue_text));
  end loop;
  if p_artifact is distinct from private.caption_bytes(cues,p_format,language,'generated') then
    raise exception 'Noncanonical generated captions' using errcode='22023'; end if;
  return jsonb_build_object('cues',cues,'language',language);
end $$;

create function private.caption_revisions_impl(p_workspace uuid,p_job uuid,p_action text,
  p_revision integer,p_payload jsonb,p_consent boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  actor uuid:=auth.uid(); job private.durable_jobs%rowtype; media private.neural_media%rowtype;
  head private.neural_caption_heads%rowtype; saved private.neural_caption_revisions%rowtype;
  current_version integer:=0; latest integer:=0; requested integer; original_format text; original_sha text;
  head_sha text; document jsonb; summary jsonb; history jsonb; selected jsonb; source_current boolean;
  original_language text; edit jsonb; base_cue jsonb; cues jsonb:='[]'::jsonb; ordinal integer:=0;
  content bytea; format text; language text; expected integer;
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
  document:=private.generated_caption_document(media.artifact,original_format);
  original_language:=document->>'language';
  select * into head from private.neural_caption_heads where job_id=p_job for update;
  if found then current_version:=head.version; latest:=head.head_revision; end if;
  head_sha:=original_sha;
  if latest>0 then
    select * into saved from private.neural_caption_revisions where job_id=p_job and revision=latest;
    if not found or (saved.actor_id,saved.workspace_id,saved.generated_sha256,saved.source_token,saved.source_sha256)
      is distinct from (actor,p_workspace,original_sha,media.source->>'token',media.source_sha256) then
      raise exception 'Invalid caption history binding' using errcode='42501'; end if;
    head_sha:=saved.sha256;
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
    if (p_payload-array['expected_version','expected_sha256','format','language','edits','data','sha256'])<>'{}'::jsonb
      or not (p_payload ?& array['format','language','edits','data','sha256'])
      or jsonb_typeof(p_payload->'format') is distinct from 'string'
      or coalesce(p_payload->>'format','') not in ('srt','vtt')
      or jsonb_typeof(p_payload->'language') not in ('null','string')
      or ((p_payload->>'language') is not null and (p_payload->>'language') !~ '^[A-Za-z]{2,8}(-[A-Za-z0-9]{1,8}){0,3}$')
      or jsonb_typeof(p_payload->'edits') is distinct from 'array'
      or jsonb_array_length(p_payload->'edits')<>jsonb_array_length(document->'cues')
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
      base_cue:=document->'cues'->(ordinal-1);
      cues:=cues||jsonb_build_array(jsonb_set(base_cue,'{text}',edit->'text',false));
    end loop;
    format:=p_payload->>'format'; language:=p_payload->>'language';
    content:=private.caption_bytes(cues,format,language,'user_edited');
    if replace(encode(content,'base64'),E'\n','') is distinct from p_payload->>'data'
      or encode(sha256(content),'hex') is distinct from p_payload->>'sha256' then
      raise exception 'Caption artifact differs from reviewed text and fixed timing' using errcode='22023'; end if;
    insert into private.neural_caption_revisions(job_id,revision,previous_revision,previous_sha256,
      generated_sha256,source_token,source_sha256,workspace_id,actor_id,format,language,cues,artifact,sha256)
    values(p_job,current_version+1,latest,head_sha,original_sha,media.source->>'token',media.source_sha256,
      p_workspace,actor,format,language,cues,content,encode(sha256(content),'hex'));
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
    'created_at',job.finished_at);
  history:=jsonb_build_array(summary)||(select coalesce(jsonb_agg(jsonb_build_object(
    'revision',r.revision,'sha256',r.sha256,'mime',case r.format when 'srt' then 'application/x-subrip' else 'text/vtt' end,
    'bytes',octet_length(r.artifact),'origin','user_edited','language',r.language,
    'language_origin',case when r.language is null then 'unspecified' else 'user_supplied' end,
    'created_at',r.created_at) order by r.revision),'[]'::jsonb)
    from private.neural_caption_revisions r where r.job_id=p_job);
  if p_action<>'history' and source_current then
    requested:=case when p_action='read' then coalesce(p_revision,latest) else latest end;
    if requested=0 then
      selected:=summary||jsonb_build_object('cues',document->'cues',
        'data',replace(encode(media.artifact,'base64'),E'\n',''));
    else
      select * into saved from private.neural_caption_revisions where job_id=p_job and revision=requested;
      if not found then raise exception 'Caption revision unavailable' using errcode='42501'; end if;
      select value into selected from jsonb_array_elements(history) where (value->>'revision')::integer=requested;
      selected:=selected||jsonb_build_object('cues',saved.cues,
        'data',replace(encode(saved.artifact,'base64'),E'\n',''));
    end if;
  end if;
  if media.expires_at<=clock_timestamp() or not private.job_actor_allowed(p_workspace,actor) then
    raise exception 'Caption access expired' using errcode='42501'; end if;
  return jsonb_build_object('workspace_id',p_workspace,'actor_id',actor,'job_id',p_job,
    'source_token',media.source->>'token','source_sha256',media.source_sha256,
    'generated_sha256',original_sha,'expires_at',media.expires_at,'version',current_version,
    'head_revision',latest,'head_sha256',head_sha,'history',history,'selected',selected);
end $$;

create function public.caption_revisions(p_workspace uuid,p_job uuid,p_action text,
  p_revision integer,p_payload jsonb,p_consent boolean)
returns jsonb language sql security invoker set search_path='' as $$
  select private.caption_revisions_impl(p_workspace,p_job,p_action,p_revision,p_payload,p_consent)
$$;

revoke all on function private.immutable_caption_revision(),private.caption_text_allowed(text),
  private.caption_bytes(jsonb,text,text,text),private.generated_caption_document(bytea,text),
  private.caption_revisions_impl(uuid,uuid,text,integer,jsonb,boolean),
  public.caption_revisions(uuid,uuid,text,integer,jsonb,boolean)
  from public,anon,authenticated,service_role;
grant execute on function private.caption_revisions_impl(uuid,uuid,text,integer,jsonb,boolean),
  public.caption_revisions(uuid,uuid,text,integer,jsonb,boolean) to authenticated;
commit;
