-- rs-state.sql: read-only. Where the release stands. Before (RUN step 2) it must read exactly:
--   S ledger 20270206000500 present, 20270206000550 absent, later 1 (20270209000000)
--     (20270209000000 is nightly_prune_fix, live since 25 Dec 01:36: it only corrects a column name in the nightly log clean-up
--      job, commit 3a964922, and touches nothing of this release. Any other later number is a stop.)
--   S guard ... as expected true      (five lines: the live functions are the bodies the migration was written for)
--   S new functions 0      S new columns 0      S blockers 0
-- After the migration: 550 present, the five guards false, new functions 3, new columns 5. Counts only.
begin transaction read only;
\pset format unaligned
\pset tuples_only on
\pset pager off
select 'W ' || to_char(clock_timestamp() at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"');
select 'S ledger 20270206000500 ' || case when bool_or(version = '20270206000500') then 'present' else 'absent' end || ', 20270206000550 ' || case when bool_or(version = '20270206000550') then 'present' else 'absent' end
       || ', later ' || count(*) filter (where version > '20270206000550') || coalesce(' (' || string_agg(version, ', ' order by version) filter (where version > '20270206000550') || ')', '') from supabase_migrations.schema_migrations;
select 'S guard s_inventory_receipt_confirm_core_v1 as expected ' || coalesce((select (md5(replace(prosrc, chr(13), '')) = '6f1e7dc8c1dc43cd6dfb9cf2f92f9af9')::text from pg_proc where oid = to_regprocedure('public.s_inventory_receipt_confirm_core_v1(uuid,jsonb,date,text,boolean)')), 'MISSING');
select 'S guard inventory_receipt_undo_v1 as expected ' || coalesce((select (md5(replace(prosrc, chr(13), '')) = '589b583719a611445fcd88a6c1badf92')::text from pg_proc where oid = to_regprocedure('public.inventory_receipt_undo_v1(uuid)')), 'MISSING');
select 'S guard inventory_receipt_draft_v1 as expected ' || coalesce((select (md5(replace(prosrc, chr(13), '')) = '0c479d1c5074ece56529743190a69e24')::text from pg_proc where oid = to_regprocedure('public.inventory_receipt_draft_v1(uuid)')), 'MISSING');
select 'S guard s_d479_scan_post_core_v1 as expected ' || coalesce((select (md5(replace(prosrc, chr(13), '')) = '632a549fcb7021765cc87a2bcf2c6d31')::text from pg_proc where oid = to_regprocedure('public.s_d479_scan_post_core_v1(uuid,jsonb,jsonb,text,boolean)')), 'MISSING');
select 'S guard receipt_scan_undo_v1 as expected ' || coalesce((select (md5(replace(prosrc, chr(13), '')) = '1b8a8bf27de327bb3b3b35fbcd38ced0')::text from pg_proc where oid = to_regprocedure('public.receipt_scan_undo_v1(uuid,text)')), 'MISSING');
select 'S new functions ' || count(*) from pg_proc where pronamespace = 'public'::regnamespace and proname in ('inventory_receipt_confirm_v2', 'receipt_lookalike_v1', 's_receipt_lookalike_v1');
select 'S new columns ' || count(*) from information_schema.columns where table_schema = 'public' and (table_name, column_name) in (('inventory_receipt_drafts', 'order_no'), ('inventory_receipt_drafts', 'tracking_no'), ('inventory_receipt_drafts', 'photo_sha256'), ('receipt_item_aliases', 'forgotten_at'), ('receipt_item_aliases', 'pack_read'));
select 'S open drafts ' || count(*) filter (where status = 'draft') || ', confirmed ' || count(*) filter (where status = 'confirmed') || ', matches ' || (select count(*) from public.receipt_item_aliases) from public.inventory_receipt_drafts;
select 'S blockers ' || count(*) from pg_stat_activity where datname = current_database() and state <> 'idle' and xact_start < now() - interval '5 minutes';
-- the receipt that would not save (RUN "Look"): only counts, no names. A draft of the last 3 days whose date reads over a year old, by what became of it
select 'L drafts since 22 Dec with a date over a year old: ' || count(*) || coalesce(' (' || string_agg(distinct status, ', ') || ')', '') from public.inventory_receipt_drafts where created_at >= '2026-12-21 16:00+00' and purchased_on < current_date - 365;
select 'L purchases dated 23 to 25 Dec 2026: ' || count(*) from public.inventory_purchases where purchased_at between '2026-12-23' and '2026-12-25';
rollback;
