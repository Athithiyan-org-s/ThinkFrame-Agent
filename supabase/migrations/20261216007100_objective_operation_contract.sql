-- AAI-02/03. Initial identity is the accepted proposal. Evidence always comes from real jobs.
begin;
create or replace function private.bind_intake_graph(w uuid,r uuid,d text,b jsonb)
returns void language plpgsql security definer set search_path='' as $body$
declare
  g jsonb:=private.reviewable_graph((b#>'{plan,route_graph}')::text);
  items jsonb:=b#>'{intake,deliverables}';
  n jsonb; k integer:=0; item jsonb; deps jsonb;
begin
  if b#>>'{plan,strategy}'='direct' or jsonb_typeof(items) is distinct from 'array'
    or g is null or g is distinct from b#>'{plan,route_graph}' or jsonb_array_length(items) not between 2 and 5
    or jsonb_array_length(g->'tasks')<>jsonb_array_length(items)
    or not private.workspace_feature_allowed(w,'agents') then
    raise exception 'Invalid reviewed operation graph' using errcode='42501';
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
    if n->>'id' is distinct from 'work_'||k::text or n->'after' is distinct from deps
      or n->>'objective' is distinct from (item->>'outcome')||E'\n'||(item->>'completion')
      or n->>'action' not in ('local','knowledge','tool','media')
      or n ? 'when'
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


-- A typed operation cannot be downgraded to an unreviewed text answer.
create function private.intake_operation_contract() returns trigger
language plpgsql security definer set search_path='' as $body$
declare k integer:=0; item jsonb; op jsonb;
begin
  if new.plan->'blockers' is distinct from '[]'::jsonb then return new; end if;
  for item in select value from jsonb_array_elements(new.plan->'requirements') loop
    if item ? 'operation' then
      op:=new.plan->'route_graph'->'tasks'->(k-1);
      if k=0 or item->'operation' is distinct from (op-array['id','objective','max_output','after'])
        or coalesce(op->>'action','') not in ('tool','media') then
        raise exception 'Missing exact operation' using errcode='22023';
      end if;
    end if;
    k:=k+1;
  end loop;
  return new;
end
$body$;
revoke all on function private.intake_operation_contract() from public,anon,authenticated,service_role;
create trigger intake_operation_contract before insert on private.objective_plan_revisions
for each row execute function private.intake_operation_contract();
commit;
