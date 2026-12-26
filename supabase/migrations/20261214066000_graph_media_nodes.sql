-- Add supported registered neural media operations as explicitly approved
-- graph nodes. Media remains a private neural_media durable job.
begin;
create or replace function private.reviewable_graph(p_text text) returns jsonb
language plpgsql immutable set search_path='' as $fn$
declare
  plan jsonb; node jsonb; ids text[]:='{}'; referenced text[]:='{}';
  expected_sinks text[]; node_id text; deps text[]; dependency text;
  condition jsonb; tool_name text; input_text text;
  n integer; i integer:=0; cap integer; local_reserved integer:=0;
begin
  if p_text is null or octet_length(p_text)>16384 then return null; end if;
  plan:=p_text::jsonb;
  if jsonb_typeof(plan) is distinct from 'object'
    or plan-array['version','tasks']<>'{}'::jsonb
    or plan->'version' is distinct from '1'::jsonb
    or jsonb_typeof(plan->'tasks') is distinct from 'array' then return null; end if;
  n:=jsonb_array_length(plan->'tasks');
  if n not between 2 and 15 then return null; end if;

  for node in select value from jsonb_array_elements(plan->'tasks') loop
    i:=i+1;
    node_id:=node->>'id';
    if jsonb_typeof(node) is distinct from 'object'
      or not(node ?& array['id','action','objective','max_output','after'])
      or node-array['id','action','objective','max_output','after','when','tool','input','family','prompt','seed']<>'{}'::jsonb
      or jsonb_typeof(node->'id') is distinct from 'string'
      or coalesce(node_id,'') !~ '^[a-z][a-z0-9_-]{0,15}$' or node_id=any(ids)
      or jsonb_typeof(node->'objective') is distinct from 'string'
      or octet_length(btrim(node->>'objective')) not between 1 and 240
      or jsonb_typeof(node->'max_output') is distinct from 'number'
      or coalesce(node->>'max_output','') !~ '^[0-9]{1,3}$'
      or jsonb_typeof(node->'after') is distinct from 'array'
      or jsonb_array_length(node->'after')>14 then return null; end if;

    cap:=(node->>'max_output')::integer;
    select coalesce(array_agg(value),'{}'::text[]) into deps
      from jsonb_array_elements_text(node->'after');
    if cardinality(deps)<>jsonb_array_length(node->'after')
      or cardinality(deps)<>cardinality(array(select distinct unnest(deps)))
      or exists(select from unnest(deps) d where not d=any(ids)) then return null; end if;

    if node ? 'when' then
      condition:=node->'when';
      if i=n or jsonb_typeof(condition) is distinct from 'object'
        or not(condition ?& array['node','field','op'])
        or condition-array['node','field','op','value']<>'{}'::jsonb
        or jsonb_typeof(condition->'node') is distinct from 'string'
        or not (condition->>'node'=any(deps))
        or coalesce(condition->>'field','') not in ('kind','text')
        or coalesce(condition->>'op','') not in
          ('exists','equals','not_equals','contains','not_contains')
        or (condition->>'op'='exists' and condition ? 'value')
        or (condition->>'op'<>'exists' and (
          jsonb_typeof(condition->'value') is distinct from 'string'
          or octet_length(condition->>'value')>256)) then return null; end if;
    end if;

    if i<n then
      if node_id='finish' then return null; end if;
      case node->>'action'
        when 'local' then
          if cap not between 1 and 160 or node ? 'tool' or node ? 'input' then return null; end if;
          local_reserved:=local_reserved+768+cap;
        when 'gemini' then
          if cap not between 1 and 160 or node ? 'tool' or node ? 'input' then return null; end if;
        when 'tool' then
          tool_name:=node->>'tool'; input_text:=node->>'input';
          if cap<>0 or tool_name not in ('text_stats','sha256','json_keys','line_diff','media_info')
            or jsonb_typeof(node->'tool') is distinct from 'string'
            or jsonb_typeof(node->'input') is distinct from 'string'
            or octet_length(input_text)>8192 then return null; end if;
          if tool_name='media_info' and (
            input_text !~ '^[0-9a-f]+$' or length(input_text) not between 16 and 8192
            or length(input_text)%2<>0) then return null; end if;
        when 'knowledge' then
          tool_name:=node->>'tool'; input_text:=node->>'input';
          if cap<>0 or tool_name is distinct from 'knowledge_search'
            or jsonb_typeof(node->'input') is distinct from 'string'
            or octet_length(input_text)>512 or node ? 'family' or node ? 'prompt' or node ? 'seed' then return null; end if;
          begin
            condition:=input_text::jsonb;
          exception when invalid_text_representation then return null;
          end;
          if jsonb_typeof(condition) is distinct from 'object'
            or not(condition ? 'query') or condition-'query'<>'{}'::jsonb
            or jsonb_typeof(condition->'query') is distinct from 'string'
            or length(btrim(condition->>'query')) not between 1 and 256 then return null; end if;
        when 'media' then
          if cap<>0 or node ? 'tool' or node ? 'input'
            or jsonb_typeof(node->'family') is distinct from 'string'
            or node->>'family' not in ('speech-caption-srt','speech-caption-vtt','video-understanding',
              'blip-vqa','stable-edit','image-filter','audio-filter','video-frame','video-clip',
              'stable-diffusion','vits','musicgen','text-to-video')
            or jsonb_typeof(node->'prompt') is distinct from 'string'
            or octet_length(node->>'prompt') not between 1 and 256
            or jsonb_typeof(node->'seed') is distinct from 'number'
            or coalesce(node->>'seed','') !~ '^[0-9]{1,10}
          return null;
      end case;
      ids:=array_append(ids,node_id);
      referenced:=referenced||deps;
    else
      expected_sinks:=array(select value from unnest(ids) with ordinality x(value,ordinal)
        where not value=any(referenced) order by ordinal);
      if node_id<>'finish' or node->>'action' is distinct from 'local'
        or cap not between 1 and 256 or deps is distinct from expected_sinks
        or node ? 'tool' or node ? 'input' then return null; end if;
      local_reserved:=local_reserved+768+cap;
      if local_reserved>5120 then return null; end if;
    end if;
  end loop;
  return plan;
exception when invalid_text_representation or numeric_value_out_of_range then return null;
end
$fn$;

            or (node->>'seed')::bigint>2147483647 then return null; end if;
        when 'media' then
          if cap<>0 or node ? 'tool' or node ? 'input'
            or jsonb_typeof(node->'family') is distinct from 'string'
            or node->>'family' not in ('speech-caption-srt','speech-caption-vtt','video-understanding',
              'blip-vqa','stable-edit','image-filter','audio-filter','video-frame','video-clip',
              'stable-diffusion','vits','musicgen','text-to-video')
            or jsonb_typeof(node->'prompt') is distinct from 'string'
            or octet_length(node->>'prompt') not between 1 and 256
            or jsonb_typeof(node->'seed') is distinct from 'number'
            or coalesce(node->>'seed','') !~ '^[0-9]{1,10}$'
            or (node->>'seed')::bigint>2147483647 then return null; end if;
        else
          return null;
      end case;
      ids:=array_append(ids,node_id);
      referenced:=referenced||deps;
    else
      expected_sinks:=array(select value from unnest(ids) with ordinality x(value,ordinal)
        where not value=any(referenced) order by ordinal);
      if node_id<>'finish' or node->>'action' is distinct from 'local'
        or cap not between 1 and 256 or deps is distinct from expected_sinks
        or node ? 'tool' or node ? 'input' then return null; end if;
      local_reserved:=local_reserved+768+cap;
      if local_reserved>5120 then return null; end if;
    end if;
  end loop;
  return plan;
exception when invalid_text_representation or numeric_value_out_of_range then return null;
end
$fn$;

create or replace function private.route_release(w uuid,a uuid,s uuid)
returns jsonb language plpgsql security definer set search_path='' as $fn$
declare
  j private.durable_jobs%rowtype;
  body text;
  released jsonb;
  graph_node text;
  workflow_plan jsonb;
  output jsonb;
  media private.neural_media%rowtype;
  media_text text;
begin
  if s is null then return null; end if;
  select q.* into j from private.durable_jobs q join private.route_decisions d on d.id=q.id
    where q.id=s and q.workspace_id=w and q.actor_id=a
      and q.state='succeeded' and q.cancel_requested_at is null for share of q;
  if not found then return null; end if;
  if j.kind='local_chat' and exists(
      select from private.local_ai_runs where id=s and expires_at>clock_timestamp()) then
    body:=j.result->>'text';
  elsif j.kind='gemini_chat' then
    select private.gemini_chat_projection(j,r) into released
      from private.gemini_chat_runs r where r.id=s
        and r.objective_stopped_at is null and r.expires_at>clock_timestamp();
    if released->>'answer_state'='available' then body:=released->>'answer'; end if;
  elsif j.kind='workflow_run' then
    select l.graph_node into graph_node from private.route_legs l where l.id=s;
    select r.plan into workflow_plan from private.tool_workflow_runs r
      where r.id=s and r.workspace_id=w and r.actor_id=a;
    output:=j.result->'nodes'->'result';
    if graph_node is not null and workflow_plan is not null
      and jsonb_typeof(output)='object' then
      body:=jsonb_build_object('node',graph_node,'tool',workflow_plan->0->>'tool',
        'data',output)::text;
    end if;
  elsif j.kind='neural_media' then
    select n.* into media from private.neural_media n
      where n.id=s and n.expires_at>clock_timestamp() and n.artifact is not null
        and encode(sha256(n.artifact),'hex')=j.result->>'sha256'
        and (n.source is null or exists(
          select from private.vision_sources(w,a) x where x=n.source))
        and (n.caption_source is null or exists(
          select from private.vision_sources(w,a) x where x=n.caption_source));
    if found then
      media_text:=null;
      if media.route->>'family' in ('video-understanding','speech-caption-srt',
          'speech-caption-vtt','blip-vqa') then
        begin
          media_text:=convert_from(media.artifact,'UTF8');
        exception when character_not_in_repertoire then
          media_text:=null;
        end;
      end if;
      body:=jsonb_build_object('node',(
          select l.graph_node from private.route_legs l where l.id=s),
        'family',media.route->>'family','operation',media.prompt,
        'source_sha256',media.source_sha256,'caption_sha256',media.caption_sha256,
        'artifact_sha256',j.result->>'sha256','mime',j.result->>'mime',
        'text',case when media_text is null then null else left(media_text,400) end
      )::text;
    end if;
  end if;
  if length(btrim(body))>0 then
    return jsonb_build_object('kind',j.kind,'excerpt',left(body,800),
      'digest',encode(sha256(convert_to(body,'UTF8')),'hex'));
  end if;
  return null;
end
$fn$;

create function public.submit_graph_media_node(
  p_workspace uuid,p_id uuid,p_root uuid,p_node text,p_graph_digest text,p_consent boolean,
  p_route jsonb,p_source text,p_caption_source text
) returns jsonb language plpgsql security definer set search_path='' as $fn$
declare
  actor uuid:=auth.uid();
  root private.route_roots%rowtype;
  snapshot jsonb;
  node jsonb;
  sources jsonb;
  source_id uuid;
  source_digest text;
  peer_refs jsonb;
  family text;
  prompt text;
  seed integer;
  decision_digest text;
  submitted jsonb;
  j private.durable_jobs%rowtype;
  prior private.route_decisions%rowtype;
  leg private.route_legs%rowtype;
begin
  if actor is null or not private.job_actor_allowed(p_workspace,actor)
    or p_consent is distinct from true or p_id is null or p_root is null
    or p_node is null or p_graph_digest is null or p_route is null
    or p_source is null or p_source !~ '^[a-f0-9]{64}$'
    or (p_caption_source is not null and p_caption_source !~ '^[a-f0-9]{64}$') then
    raise exception 'Forbidden' using errcode='42501'; end if;
  perform pg_advisory_xact_lock(hashtextextended(p_id::text,0));
  select r.* into strict root from private.route_roots r
    join private.durable_jobs j on j.id=r.root_id
    where r.root_id=p_root and j.workspace_id=p_workspace and j.actor_id=actor
      and j.kind='local_chat' and r.graph_requested and r.graph_digest=p_graph_digest
      and r.stopped_at is null and r.expires_at>clock_timestamp()
    for update of r;
  snapshot:=public.review_route_graph(p_workspace,p_root,false,null);
  select value into node from jsonb_array_elements(snapshot->'nodes')
    where value->>'id'=p_node;
  if snapshot->>'state'<>'bound' or snapshot->>'graph_digest' is distinct from p_graph_digest
    or node is null or node->>'ready' is distinct from 'true'
    or node->>'action' is distinct from 'media' then
    raise exception 'Graph media node unavailable' using errcode='42501'; end if;
  family:=node->>'family'; prompt:=node->>'prompt'; seed:=(node->>'seed')::integer;
  if p_route->>'workspace' is distinct from p_workspace::text
    or p_route->>'family' is distinct from family then
    raise exception 'Media route does not match reviewed node' using errcode='23505'; end if;
  sources:=node->'dependency_sources';
  if jsonb_typeof(sources) is distinct from 'array' or jsonb_array_length(sources)<1 then
    raise exception 'Media dependencies unavailable' using errcode='42501'; end if;
  perform 1 from private.durable_jobs j
    join jsonb_array_elements(sources) s on j.id=(s->>'id')::uuid
    where j.workspace_id=p_workspace and j.actor_id=actor and j.state='succeeded'
    for share of j;
  if exists(select 1 from jsonb_array_elements(sources) s
      where private.route_source(p_workspace,actor,(s->>'id')::uuid)->>'digest'
        is distinct from s->>'digest') then
    raise exception 'Media dependency release changed' using errcode='40001'; end if;
  source_id:=(sources->0->>'id')::uuid;
  source_digest:=sources->0->>'digest';
  peer_refs:=coalesce((
    select jsonb_agg(jsonb_build_object('id',v->>'id','digest',v->>'digest') order by ord)
    from jsonb_array_elements(sources) with ordinality t(v,ord) where ord>1
  ),'[]'::jsonb);
  decision_digest:=encode(sha256(convert_to(jsonb_build_object(
    'graph_digest',p_graph_digest,'node',node,'sources',sources,'route',p_route,
    'source',p_source,'caption_source',p_caption_source
  )::text,'UTF8')),'hex');

  submitted:=private.neural_jobs_impl(p_workspace,'submit',p_id,p_route,prompt,seed,
    true,p_source,p_caption_source);
  select * into strict j from private.durable_jobs where id=p_id and kind='neural_media';
  select * into prior from private.route_decisions where id=p_id;
  if found then
    select * into strict leg from private.route_legs where id=p_id;
    if prior.decision is distinct from decision_digest or prior.model is distinct from 'media:'||family
      or prior.source_id is distinct from source_id or prior.source_digest is distinct from source_digest
      or prior.peers is distinct from peer_refs or leg.root_id is distinct from p_root
      or leg.graph_node is distinct from p_node then
      raise exception 'Graph media replay changed' using errcode='23505'; end if;
  else
    if root.revision>=16 then raise exception 'Graph node ceiling reached' using errcode='42501'; end if;
    update private.route_roots set revision=revision+1
      where root_id=p_root and revision=root.revision and revision<16
        and stopped_at is null and expires_at>clock_timestamp()
      returning * into root;
    if not found then raise exception 'Graph revision changed' using errcode='40001'; end if;
    insert into private.route_decisions(
      id,model,decision,binding,evidence,source_id,source_digest,grouped,peers
    ) values(p_id,'media:'||family,decision_digest,null,null,source_id,source_digest,true,peer_refs);
    insert into private.route_legs(id,root_id,revision,hosted_tokens,local_output,graph_node)
      values(p_id,p_root,root.revision,0,0,p_node);
  end if;
  return private.job_projection(j)||jsonb_build_object('graph_root',p_root,
    'graph_node',p_node,'decision_digest',decision_digest,'submitted',submitted);
end
$fn$;


revoke all on function public.submit_graph_media_node(
  uuid,uuid,uuid,text,text,boolean,jsonb,text,text
) from public,anon,authenticated,service_role;
grant execute on function public.submit_graph_media_node(
  uuid,uuid,uuid,text,text,boolean,jsonb,text,text
) to authenticated;
commit;
