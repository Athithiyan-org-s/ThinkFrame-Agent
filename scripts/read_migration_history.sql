-- Read on the intended target using psql -XAtq -v ON_ERROR_STOP=1 -v target=...
-- Only identities and digests leave PostgreSQL. Never export the statements.
select json_build_object(
  'schema', 'thinkframe.migration-history.v2',
  'target', :'target',
  'observed_at', statement_timestamp(),
  'complete', true,
  'row_count', count(*),
  'migrations', coalesce(json_agg(json_build_object(
    'version', version,
    'name', name,
    'normalized_sha256', case when cardinality(statements) = 1 then
      encode(sha256(convert_to(btrim(
        replace(array_to_string(statements, chr(10)), chr(13) || chr(10), chr(10)),
        E' \t\r\n'), 'UTF8')), 'hex')
    end
  ) order by version), '[]'::json)
) as snapshot
from supabase_migrations.schema_migrations;
