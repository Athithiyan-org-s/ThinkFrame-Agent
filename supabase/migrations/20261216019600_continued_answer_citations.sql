-- Use all retained synthesis manifests. Never read the source jobs again,
-- extend their retention, or replace an earlier partial outcome with success.
alter function private.review_route_graph_before_audit(uuid,uuid,boolean,text)
    rename to review_graph_before_continued_citations;

create function private.review_route_graph_before_audit(
    p_workspace uuid, p_root uuid, p_bind boolean default false, p_digest text default null
) returns jsonb language plpgsql security definer set search_path='' as $$
declare
    report jsonb;
    missing jsonb;
begin
    report := private.review_graph_before_continued_citations(p_workspace,p_root,p_bind,p_digest);
    if report->>'state' is distinct from 'bound'
       or coalesce(report->>'objective_state','') not in ('completed','partially_completed')
       or report->>'execution_history_erased' = 'true'
       or report->>'synthesis_history_unavailable' = 'true'
       or coalesce(jsonb_array_length(report->'synthesis_parts'),0) not between 1 and 8 then
        return report;
    end if;

    -- A citation can span two parts. Match complete identifiers, not a
    -- substring inside a longer identifier. Keep first-seen source order.
    with parts as (
        select part, n from jsonb_array_elements(report->'synthesis_parts') with ordinality p(part,n)
    ), sources as (
        select s->>'id' as id, n, i
        from parts cross join lateral jsonb_array_elements(part#>'{manifest,sources}') with ordinality x(s,i)
        where i <= 14 and s->>'id' ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    ), expected as (
        select distinct on (id) id, n, i from sources order by id,n,i
    ), answer as (
        select lower(string_agg(part->>'text','' order by n)) as body from parts
    )
    select jsonb_agg(id order by n,i) into missing from expected cross join answer
    where body !~ ('(^|[^a-z0-9_-])' || id || '([^a-z0-9_-]|$)');

    if missing is not null then
        report := report || jsonb_build_object('objective_state','partially_completed','missing_citations',missing);
    end if;
    return report;
end $$;

revoke all on function private.review_route_graph_before_audit(uuid,uuid,boolean,text)
    from public,anon,authenticated,service_role;
