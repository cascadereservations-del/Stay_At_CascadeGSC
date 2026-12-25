-- rs-after.sql: read-only, after the release. Every numbered line must read ok. Counts only.
begin transaction read only;
\pset format unaligned
\pset tuples_only on
\pset pager off
select case when ok then 'ok      ' else 'NOT OK  ' end || n || '. ' || what from (values
  (1, 'the ledger holds 20270206000550', exists (select 1 from supabase_migrations.schema_migrations where version = '20270206000550')),
  (2, 'signed-in staff can call the new confirm and the check, a visitor cannot', has_function_privilege('authenticated', 'public.inventory_receipt_confirm_v2(uuid,jsonb,date,text,boolean)', 'execute') and not has_function_privilege('anon', 'public.inventory_receipt_confirm_v2(uuid,jsonb,date,text,boolean)', 'execute')
      and has_function_privilege('authenticated', 'public.receipt_lookalike_v1(uuid)', 'execute') and not has_function_privilege('anon', 'public.receipt_lookalike_v1(uuid)', 'execute')),
  (3, 'the earlier app keeps its way in (confirm v1)', has_function_privilege('authenticated', 'public.inventory_receipt_confirm_v1(uuid,jsonb,date,text)', 'execute')),
  (4, 'the receipt reader can read the matches and write the new columns', has_table_privilege('service_role', 'public.receipt_item_aliases', 'select') and has_table_privilege('service_role', 'public.inventory_receipt_drafts', 'insert')),
  (5, 'no match was marked forgotten by the release itself', not exists (select 1 from public.receipt_item_aliases where forgotten_at is not null)
      or exists (select 1 from public.inventory_receipt_drafts where status in ('cancelled', 'scan_undone') and confirmed_at is not null)),
  (6, 'no stock item is below zero because of it', not exists (select 1 from public.inventory_items where qty_on_hand < 0))
) v(n, what, ok) order by n;
rollback;
