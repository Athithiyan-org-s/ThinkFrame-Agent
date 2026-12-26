-- A revision of another branch does not cancel the user's cancellation.
-- A materially changed definition still goes through separate exact review.
create or replace function private.graph_node_cancelled(p_root uuid,p_node text)
returns boolean language sql stable security definer set search_path='' as $body$
  select exists(
    select 1 from private.route_roots r
    cross join lateral jsonb_array_elements(r.graph_cancellations) c
    cross join lateral jsonb_array_elements(coalesce(r.graph_plan->'tasks','[]'::jsonb)) current_node
    where r.root_id=p_root and c->>'node'=p_node and current_node->>'id'=p_node
      and (c->>'graph_digest'=r.graph_digest or not exists (
        select 1 from jsonb_array_elements(r.graph_revisions) revision
        cross join lateral jsonb_array_elements(coalesce(revision->'plan'->'tasks','[]'::jsonb)) previous_node
        where revision->>'graph_digest'=c->>'graph_digest' and previous_node->>'id'=p_node
          and previous_node is distinct from current_node
      ))
  )
$body$;
revoke all on function private.graph_node_cancelled(uuid,text) from public,anon,authenticated,service_role;
