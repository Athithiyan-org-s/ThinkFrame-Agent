begin;
create function public.objective_media_inputs(p_workspace uuid,p_tokens text[]) returns jsonb
language plpgsql security definer set search_path='' as $body$
declare a uuid:=auth.uid();
begin
  if a is null or private.job_actor_allowed(p_workspace,a) is not true
    or private.workspace_feature_allowed(p_workspace,'media') is not true
    or cardinality(p_tokens) not between 1 and 2 then
    raise exception 'Media unavailable' using errcode='42501';
  end if;
  return (select coalesce(jsonb_agg(s),'[]') from private.vision_sources(p_workspace,a) s
          where s->>'token'=any(p_tokens));
end
$body$;
revoke all on function public.objective_media_inputs(uuid,text[]) from public,anon,authenticated,service_role;
grant execute on function public.objective_media_inputs(uuid,text[]) to authenticated;

alter function private.objective_local_knowledge(uuid,uuid,jsonb,text) rename to objective_before_media;
create function private.objective_local_knowledge(p_workspace uuid,p_actor uuid,p_sources jsonb,p_prompt text)
returns jsonb language plpgsql security definer set search_path='' as $body$
declare docs jsonb:='[]'; src jsonb;
begin
  for src in select value from jsonb_array_elements(p_sources) loop
    if src->>'kind' in ('image','audio','video','attachment') then
      if private.workspace_feature_allowed(p_workspace,'media') is not true or not exists(
        select from private.vision_sources(p_workspace,p_actor) s where s->>'token'=src->>'digest'
          and s->>'object'=src->>'id' and s->>'version'=src->>'version') then
        raise exception 'Media source expired or changed' using errcode='42501';
      end if;
    else docs:=docs||jsonb_build_array(src); end if;
  end loop;
  if docs=p_sources then return private.objective_before_media(p_workspace,p_actor,docs,p_prompt); end if;
  if private.job_actor_allowed(p_workspace,p_actor) is not true or jsonb_array_length(p_sources)>6
    or octet_length(p_prompt)>2000 then raise exception 'Source contract unavailable' using errcode='42501'; end if;
  -- Upload bytes are for the independently granted processor, never the text prompt.
  if docs='[]'::jsonb then return jsonb_build_object('input',p_prompt,
    'digest',encode(sha256(convert_to(p_prompt,'UTF8')),'hex')); end if;
  return private.objective_before_media(p_workspace,p_actor,docs,p_prompt)-'references';
end
$body$;
revoke all on function private.objective_local_knowledge(uuid,uuid,jsonb,text) from public,anon,authenticated,service_role;

create function private.guard_intake_media_binding() returns trigger
language plpgsql security definer set search_path='' as $body$
declare facts jsonb; refs jsonb; fact jsonb; g jsonb; sel jsonb; key_name text; v jsonb;
begin
  select p.plan->'media_inputs',i.intake->'sources' into facts,refs from private.objective_intakes i
    join private.objective_plan_revisions p on p.objective_id=i.id and p.proposal_id=i.admitted_proposal
    where i.id=new.root_id and i.erased_at is null;
  if not found then return new; end if;
  if old.graph_plan is null and new.graph_plan is not null then
    if (select count(*) from jsonb_array_elements(refs) r where r->>'kind' in ('image','audio','video','attachment'))
      <>coalesce(jsonb_array_length(facts),0) then raise exception 'Missing media measurements' using errcode='23505'; end if;
    for fact in select value from jsonb_array_elements(facts) loop
      if coalesce(fact->>'sha256','') !~ '^[a-f0-9]{64}$' or not exists(
        select from jsonb_array_elements(refs) r where r->>'id'=fact->>'object'
        and r->>'version'=fact->>'version' and r->>'digest'=fact->>'token') then
        raise exception 'Media measurement scope changed' using errcode='23505';
      end if;
    end loop;
  end if;
  for g in select value from jsonb_array_elements(new.graph_authorizations) where value->>'action'='media'
    and value->>'revoked_at' is null and not exists(select from jsonb_array_elements(old.graph_authorizations) previous
      where previous->>'grant_id'=value->>'grant_id') loop
    sel:=g->'selection';
    foreach key_name in array array['source','caption'] loop
      v:=sel->key_name;
      if v is null or v='null'::jsonb then continue; end if;
      if not exists(select from jsonb_array_elements(facts) f where
        f=jsonb_build_object('object',v->'object','token',v->'token','version',v->'version',
          'size',v->'size','mime',v->'mime','sha256',sel->(key_name||'_sha256'))) then
        raise exception 'Exact reviewed media bytes required' using errcode='42501';
      end if;
    end loop;
  end loop;
  return new;
end
$body$;
revoke all on function private.guard_intake_media_binding() from public,anon,authenticated,service_role;
create trigger guard_intake_media_binding before update of graph_plan,graph_authorizations on private.route_roots
  for each row execute function private.guard_intake_media_binding();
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
  if items->0 ? 'operation' or items->0->'after' is distinct from '[]'::jsonb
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
      or n->>'action' not in ('local','knowledge','tool','media')
      or n ? 'when'
      or (n->>'action'='local' and n ?| array['family','prompt','seed','input','tool'])
      or ((item ? 'operation' or n->>'action' in ('tool','media')) and
        (item->'operation' is distinct from (n-array['id','objective','max_output','after'])
        or n->>'action' not in ('tool','media')))
      or (n->>'action'='tool' and (not private.workspace_feature_allowed(w,'tools')
        or not private.workspace_feature_allowed(w,'workflows')))
      or (n->>'action'='media' and (not private.workspace_feature_allowed(w,'media')
        or n->>'family' not in ('stable-diffusion','musicgen','vits','text-to-video')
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
