#!/usr/bin/env bash
set -euo pipefail

# Isolated disposable Docker PostgreSQL rehearsal script (never touches production)
CONTAINER_NAME="${REHEARSAL_CONTAINER:-thinkframe-v7-rehearsal-pg}"
REHEARSAL_PORT="${REHEARSAL_PORT:-56432}"
STAGED_DIR="${STAGED_DIR:-/tmp/thinkframe-staged-migrations}"

if [[ "${DATABASE_URL:-}" == *"supabase.co"* ]] || [[ "${DATABASE_URL:-}" == *"prod"* ]]; then
  echo "Refusing to run against a production database destination." >&2
  exit 1
fi

rm -rf "${STAGED_DIR}"
python scripts/stage_migrations.py "${STAGED_DIR}" --empty-database

docker rm -f "${CONTAINER_NAME}" >/dev/null 2>&1 || true
docker run -d --name "${CONTAINER_NAME}" \
  -p "${REHEARSAL_PORT}:5432" \
  -e POSTGRES_PASSWORD=rehearsal_pass_only \
  public.ecr.aws/supabase/postgres:17.12.0.006 >/dev/null

for _ in $(seq 1 25); do
  if docker exec "${CONTAINER_NAME}" pg_isready -U supabase_admin >/dev/null 2>&1; then
    break
  fi
  sleep 1
done
sleep 2

docker cp "${STAGED_DIR}/supabase/migrations" "${CONTAINER_NAME}:/tmp/staged_migs"
docker exec -i "${CONTAINER_NAME}" psql -U supabase_admin -d postgres -v ON_ERROR_STOP=1 <<'SQL'
do $$ begin
  if not exists (select 1 from pg_roles where rolname='service_role') then create role service_role bypassrls; end if;
  if not exists (select 1 from pg_roles where rolname='anon') then create role anon; end if;
  if not exists (select 1 from pg_roles where rolname='authenticated') then create role authenticated; end if;
end $$;
grant usage on schema auth, storage, extensions to anon, authenticated, service_role;
alter table auth.users
  add column if not exists raw_user_meta_data jsonb,
  add column if not exists email_confirmed_at timestamptz,
  add column if not exists is_anonymous boolean default false,
  add column if not exists deleted_at timestamptz,
  add column if not exists banned_until timestamptz,
  add column if not exists confirmed_at timestamptz;
create table if not exists storage.buckets (
  id text primary key, name text, public boolean, file_size_limit bigint,
  allowed_mime_types text[], avif_autodetection boolean
);
create table if not exists storage.objects (
  id uuid primary key, bucket_id text, name text, owner_id text, owner uuid, version text,
  last_accessed_at timestamptz, metadata jsonb, created_at timestamptz, updated_at timestamptz
);
alter table storage.objects enable row level security;
create or replace function storage.foldername(text) returns text[] language sql immutable as $$
  select (string_to_array($1, '/'))[1:array_length(string_to_array($1, '/'), 1)-1]
$$;
create schema if not exists supabase_migrations;
create table if not exists supabase_migrations.schema_migrations (
  version text primary key, name text not null, statements text[]
);
SQL

docker exec "${CONTAINER_NAME}" sh -c '
set -e
i=0
for f in /tmp/staged_migs/*.sql; do
  i=$((i+1))
  b=$(basename "$f" .sql)
  v=${b%%_*}
  n=${b#*_}
  psql -U supabase_admin -d postgres -v ON_ERROR_STOP=1 -q -f "$f" >/dev/null
  psql -U supabase_admin -d postgres -v ON_ERROR_STOP=1 -q -c "insert into supabase_migrations.schema_migrations(version, name) values ('\''$v'\'', '\''$n'\'') on conflict (version) do nothing;" >/dev/null
done
echo "REHEARSAL PASSED: $i migrations applied."
'
