-- The recorded legacy vault migration revoked schema usage from authenticated.
-- Restore the original workspace RPC boundary without changing function grants
-- or exposing the private schema through PostgREST.
grant usage on schema private to authenticated;
