begin;
create or replace function private.bind_intake_graph(w uuid,r uuid,d text,b jsonb)
returns void language plpgsql security definer set search_path='' as $body$
declare
  g jsonb:=private.reviewable_graph((b#>'{plan,route_graph}')::text);
  items jsonb:=b#>'{intake,deliverables}';
  n jsonb; k integer:=0; item jsonb; deps jsonb;
begin
  if b#>>'{plan,strategy}'='direct' or jsonb_typeof(items) is distinct from 'array'
    or g is null or g is distinct from b#>'{plan,route_graph}' or jsonb_array_length(items) not between 2 and 12
    or jsonb_array_length(g->'tasks')<>jsonb_array_length(items)
    or not private.workspace_feature_allowed(w,'agents') then
    raise exception 'Invalid reviewed operation graph' using errcode='42501';
  end if;
  if items->0 ? 'when' or items->0->'required' is distinct from 'true'::jsonb or items->0 ? 'hosted_model' or items->0 ? 'operation' or items->0->'after' is distinct from '[]'::jsonb
    or b#>'{plan,requirements}' is distinct from items
    or btrim(items->0->>'outcome') ~* '^search (workspace )?knowledge for .+$' then
    raise exception 'The first deliverable must be independent local work' using errcode='22023';
  end if;
  for n in select value from jsonb_array_elements(g->'tasks') loop
    k:=k+1;
    if n->>'id'='finish' then
      if n->>'objective' is distinct from 'Synthesize the requested deliverables and report missing evidence.' then
        raise exception 'Synthesis objective changed' using errcode='23505';
      end if;
      exit;
    end if;
    item:=items->k;
    select coalesce(jsonb_agg('work_'||(a.ordinality-1)::text order by dep.ordinality),'[]'::jsonb)
      into deps from jsonb_array_elements_text(item->'after') with ordinality dep
      join jsonb_array_elements(items) with ordinality a on a.value->>'id'=dep.value and a.ordinality>1;
    if (deps<>'[]'::jsonb and item->'after' ? (items->0->>'id'))
      or ((btrim(item->>'outcome') ~* '^search (workspace )?knowledge for .+$')
        and not (item ? 'operation') and n->>'action'<>'knowledge')
      or n->>'id' is distinct from 'work_'||k::text or n->'after' is distinct from deps
      or n->>'objective' is distinct from (item->>'outcome')||E'\n'||(item->>'completion')
      or n->>'action' not in ('local','gemini','knowledge','tool','media')
      or (item ? 'hosted_model') is distinct from (n->>'action'='gemini')
      or (n->>'action'='gemini' and (b#>>'{intake,privacy}' is distinct from 'review_hosted'
        or b#>'{intake,sources}' is distinct from '[]'::jsonb or item ? 'operation'
        or b#>'{plan,specialist_routes}'->(n->>'id')->>'model' is distinct from item->>'hosted_model'
        or exists(select from jsonb_array_elements(g->'tasks') predecessor where
          deps ? (predecessor->>'id') and predecessor->>'action'<>'local')))
      or (n ? 'when') is distinct from (item ? 'when')
      or (item ? 'when' and (
        item->'required' is distinct from 'false'::jsonb
        or not (item->'after' ? (item#>>'{when,node}'))
        or n->'when' is distinct from (select jsonb_set(item->'when','{node}',to_jsonb('work_'||(parent.ordinality-1)::text))
          from jsonb_array_elements(items) with ordinality parent
          where parent.ordinality between 2 and k and parent.value->>'id'=item#>>'{when,node}')
        or (n#>>'{when,field}'='text' and n#>>'{when,op}' not in ('exists','contains'))
        or (n#>>'{when,field}'='kind' and n#>>'{when,op}' not in ('exists','equals','not_equals'))))
      or (item->'required'='true'::jsonb and exists(select from jsonb_array_elements(items) prev
        where item->'after' ? (prev->>'id') and prev->'required' is distinct from 'true'::jsonb))
      or (n->>'action'='local' and n ?| array['family','prompt','seed','input','tool'])
      or ((item ? 'operation' or n->>'action' in ('tool','media')) and
        (item->'operation' is distinct from (n-array['id','objective','max_output','after','when'])
        or n->>'action' not in ('tool','media')))
      or (n->>'action'='tool' and (not private.workspace_feature_allowed(w,'tools')
        or not private.workspace_feature_allowed(w,'workflows')))
      or (n->>'action'='media' and (not private.workspace_feature_allowed(w,'media')
        or (n->>'family' not in ('stable-diffusion','musicgen','vits','text-to-video')
          and not exists(select from jsonb_array_elements(b#>'{plan,media_inputs}') f
            where f->>'sha256' ~ '^[0-9a-f]{64}$' and case
              when n->>'family' in ('image-filter','stable-edit') then f->>'mime' like 'image/%'
              when n->>'family'='blip-vqa' then f->>'mime' ~ '^(image|video)/'
              when n->>'family' in ('video-frame','video-clip','video-understanding') then f->>'mime' like 'video/%'
              when n->>'family' in ('speech-caption-srt','speech-caption-vtt') then f->>'mime' ~ '^(audio|video)/'
              when n->>'family'='audio-filter' then f->>'mime' like
                (case when n->>'prompt'='extract-soundtrack' then 'video/%' else 'audio/%' end)
              else false end))
        or b#>'{intake,models}' is distinct from '[]'::jsonb))
      or (n->>'action'='knowledge' and (not private.workspace_feature_allowed(w,'knowledge')
        or (n->>'input')::jsonb->>'query' is distinct from
          substring(btrim(item->>'outcome') from '(?i)^search (?:workspace )?knowledge for (.+)$'))) then
      raise exception 'Operation coverage changed' using errcode='23505';
    end if;
  end loop;
  update private.route_roots set graph_requested=true,graph_digest=d,graph_plan=g,
    expires_at=least(expires_at,(b->>'expires_at')::timestamptz)
    where root_id=r and revision=1 and graph_plan is null and stopped_at is null;
  if not found then raise exception 'Graph already admitted' using errcode='23505'; end if;
  perform private.record_graph_audit_event(w,auth.uid(),'graph.plan_bound',
    jsonb_build_object('root_id',r,'graph_digest',d,'graph_revision',1,'node_count',k));
end
$body$;
revoke all on function private.bind_intake_graph(uuid,uuid,text,jsonb) from public,anon,authenticated,service_role;


commit;
