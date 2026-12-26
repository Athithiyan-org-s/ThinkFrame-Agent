-- Harden the hosted Supabase RLS auto-enable event-trigger function.
-- This is an existing platform function, not application API. Its event trigger remains enabled.
do $migration$
begin
  if to_regprocedure('public.rls_auto_enable()') is not null then
    execute 'revoke execute on function public.rls_auto_enable() from public, anon, authenticated';
  end if;
end
$migration$;
