begin;
-- Existing policies retain their monetary and per-model limits. Unknown
-- historical holds are never fabricated from the current rate catalog.
alter table private.provider_routing_policies
  add column daily_token_limit bigint check (daily_token_limit between 1 and 1000000000000),
  add column monthly_token_limit bigint check (monthly_token_limit between 1 and 1000000000000);
alter table private.provider_usage_receipts
  add column reservation_tokens integer check (reservation_tokens between 1 and 11000000);
commit;
