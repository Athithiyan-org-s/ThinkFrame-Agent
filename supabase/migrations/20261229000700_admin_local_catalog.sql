create table private.local_catalog_publications (
    model_id text primary key,
    summary jsonb not null check (jsonb_typeof(summary)='object' and octet_length(summary::text)<=16384),
    published_by uuid references auth.users(id) on delete set null,
    published_at timestamptz not null default now()
);
alter table private.local_catalog_publications enable row level security;
revoke all on private.local_catalog_publications from public, anon, authenticated;
