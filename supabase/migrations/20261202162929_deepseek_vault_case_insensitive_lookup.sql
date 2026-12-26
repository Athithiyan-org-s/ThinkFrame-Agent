create or replace function private.get_deepseek_api_key()
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select ds.decrypted_secret
  from vault.decrypted_secrets as ds
  where lower(ds.name) = 'deepseek_api_key'
  order by ds.created_at desc
  limit 1;
$$;

revoke all on function private.get_deepseek_api_key() from public, anon, authenticated;
grant execute on function private.get_deepseek_api_key() to service_role;

create or replace function public.get_deepseek_api_key()
returns text
language sql
stable
security invoker
set search_path = ''
as $$
  select private.get_deepseek_api_key();
$$;

revoke all on function public.get_deepseek_api_key() from public, anon, authenticated;
grant execute on function public.get_deepseek_api_key() to service_role;