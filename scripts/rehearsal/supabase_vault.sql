-- Empty relations only. Secret access and encryption are outside this rehearsal.
create table secrets (id uuid primary key, name text, secret text, description text);
create view decrypted_secrets as
  select id, name, description, null::timestamptz as created_at, null::timestamptz as updated_at,
         null::text as decrypted_secret from vault.secrets;
