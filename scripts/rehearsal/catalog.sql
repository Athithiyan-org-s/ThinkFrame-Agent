select
  (select count(*)::int from pg_tables where schemaname in ('public','private')) as tables,
  (select count(*)::int from pg_policies where schemaname in ('public','private')) as policies,
  (select count(*)::int from pg_index where not indisready or not indisvalid) as invalid_indexes,
  (select array_agg(n.nspname || '.' || c.relname || '.' || k.conname order by k.conname)
    from pg_constraint k left join pg_class c on c.oid=k.conrelid
    join pg_namespace n on n.oid=k.connamespace where not k.convalidated) as unvalidated,
  (select count(*)::int from pg_trigger where tgenabled in ('O','A') and
    ((tgname='require_bound_output' and tgrelid='private.aai_deliverable_artifacts'::regclass)
    or (tgname='require_aai_dispatch_capacity' and tgrelid='private.aai_sandbox_dispatches'::regclass))
  ) as active_triggers,
  exists(select from pg_attribute where attrelid='private.aai_bound_steps'::regclass
    and attname='artifact' and atttypid='uuid'::regtype and not attisdropped) as step_output,
  (select has_function_privilege('service_role',oid,'EXECUTE')
      and not has_function_privilege('authenticated',oid,'EXECUTE')
      and not has_function_privilege('anon',oid,'EXECUTE')
      and prosrc like '%''edge_count''%'
    from pg_proc where oid =
      'private.record_dependency_graph_impl(uuid,uuid,uuid,uuid,jsonb,jsonb,text[])'::regprocedure
  ) as graph_receipt;
