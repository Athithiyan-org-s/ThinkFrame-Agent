-- Support actor-bound receipt history without scanning other accounts.
create index if not exists provider_receipt_owner_history
    on private.provider_usage_receipts (user_id, created_at desc, id desc);
