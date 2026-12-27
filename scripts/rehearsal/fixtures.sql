-- Only loaded inside the disposable WASM database. No user data or real credentials.
create role service_role bypassrls;
create role anon;
create role authenticated;
create schema auth;
create schema storage;
create schema vault;
create schema extensions;
grant usage on schema auth, storage, extensions to anon, authenticated, service_role;
create table auth.users (
  id uuid primary key, email text, raw_user_meta_data jsonb, email_confirmed_at timestamptz,
  created_at timestamptz default now(), is_anonymous boolean default false,
  deleted_at timestamptz, banned_until timestamptz, confirmed_at timestamptz
);
create function auth.jwt() returns jsonb language sql stable as $$
  select coalesce(nullif(current_setting('request.jwt.claims', true), '')::jsonb, '{}')
$$;
create function auth.role() returns text language sql stable as $$
  select coalesce(nullif(current_setting('request.jwt.claim.role', true), ''), auth.jwt()->>'role')
$$;
create function auth.uid() returns uuid language sql stable as $$
  select coalesce(nullif(current_setting('request.jwt.claim.sub', true), ''), auth.jwt()->>'sub')::uuid
$$;
create table storage.buckets (
  id text primary key, name text, public boolean, file_size_limit bigint,
  allowed_mime_types text[], avif_autodetection boolean
);
create table storage.objects (
  id uuid primary key, bucket_id text, name text, owner_id text, owner uuid, version text,
  last_accessed_at timestamptz, metadata jsonb, created_at timestamptz, updated_at timestamptz
);
alter table storage.objects enable row level security;
create function storage.foldername(text) returns text[] language sql immutable as $$
  select (string_to_array($1, '/'))[1:array_length(string_to_array($1, '/'), 1)-1]
$$;
create schema supabase_migrations;
create table supabase_migrations.schema_migrations (
  version text primary key, name text not null, statements text[] not null
);
