-- Keep the public RPC and existing grants. Traverse distinct pairs, not
-- paths, so converging branches cannot multiply the work exponentially.
create or replace function private.validate_dependency_graph(
    p_id uuid, p_workspace uuid, p_actor uuid, p_plan_steps jsonb
) returns jsonb
language plpgsql security definer set search_path='' as $$
declare
    problem text;
begin
    if auth.role() is distinct from 'service_role' or p_id is null
       or private.job_actor_allowed(p_workspace, p_actor) is not true then
        raise exception 'Forbidden' using errcode='42501';
    end if;

    if jsonb_typeof(p_plan_steps) is distinct from 'array' then
        problem := 'Expected step array';
    elsif jsonb_array_length(p_plan_steps) > 128 then
        problem := 'Plan exceeds graph capacity';
    elsif exists (
        select 1 from jsonb_array_elements(p_plan_steps) as steps(item)
        where jsonb_typeof(item->'id') is distinct from 'string'
           or btrim(item->>'id') = ''
           or jsonb_typeof(coalesce(item->'depends_on', '[]'::jsonb)) <> 'array'
    ) then
        problem := 'Invalid step shape';
    elsif exists (
        select 1 from jsonb_array_elements(p_plan_steps) as steps(item)
        group by item->>'id' having count(*) > 1
    ) then
        problem := 'Duplicate step IDs';
    elsif exists (
        select 1 from jsonb_array_elements(p_plan_steps) as steps(item)
        cross join lateral jsonb_array_elements(item->'depends_on') as deps(dep)
        where jsonb_typeof(dep) <> 'string' or not exists (
            select 1 from jsonb_array_elements(p_plan_steps) as targets(target)
            where target->'id' = dep
        )
    ) then
        problem := 'Invalid dependency reference';
    elsif exists (
        with recursive edges(src, dst) as (
            select item->>'id', dep
            from jsonb_array_elements(p_plan_steps) as steps(item)
            cross join lateral jsonb_array_elements_text(item->'depends_on') as deps(dep)
        ), reachable(src, dst) as (
            select src, dst from edges
            union
            select r.src, e.dst from reachable r join edges e on e.src = r.dst
        )
        select 1 from reachable where src = dst
    ) then
        problem := 'Dependency cycle';
    end if;

    return jsonb_build_object('valid', problem is null, 'errors',
        case when problem is null then '[]'::jsonb else jsonb_build_array(problem) end);
end;
$$;
