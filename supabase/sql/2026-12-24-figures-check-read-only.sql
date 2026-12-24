-- Cascade figures check, 24 Dec 2026. READ ONLY: one read-only transaction, selects only, rolled back at the end.
-- Prints CSV blocks (marked @@name) to stdout. No guest or staff names, phones, e-mails, notes, photo paths, bank references or keys.
-- Send stdout to a private file; never commit the output (this repository is public).
\set ON_ERROR_STOP on
\pset pager off
begin transaction isolation level repeatable read read only;
set local statement_timeout = '60s';
\set P '''6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'''
\echo @@meta
copy (select now() at_utc, public.manila_today() today, (select max(version) from supabase_migrations.schema_migrations) last_migration) to stdout with csv header;
\echo @@functions
copy (select p.proname, pg_get_function_identity_arguments(p.oid) args, md5(p.prosrc) body from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.prokind = 'f' and p.proname ~ '(kpi|bill|rate|meter|expens|money|pay|metric|finance|overview|price|util|usage|supply|stay|folio|deposit|reconcil|ledger|forecast)' order by 1, 2) to stdout with csv header;
\echo @@settings
copy (select key, value from public.app_settings where key in ('utility_billing', 'bill_schedule', 'operating_start_date', 's134_stock_expense_from', 'power_watch_rate_day', 'house_times', 'avg_bookings_per_month') order by key) to stdout with csv header;
\echo @@utility_rates
copy (select left(id::text, 8) id, php_per_kwh, effective_from, source, created_at from public.utility_rates order by effective_from, created_at) to stdout with csv header;
\echo @@utility_bills
copy (select left(id::text, 8) id, kind, period, status, estimate_php, paid_php, paid_at, reading_date, reading_value, left(txn_id::text, 8) txn, created_at from public.utility_bills where property_id = :P order by period, kind) to stdout with csv header;
\echo @@meter_readings
copy (select left(id::text, 8) id, left(session_id::text, 8) session_id, electric_prev, electric_curr, electric_delta, water_prev, water_curr, water_delta, meter_flag, recorded_at, read_at, vision_electric, vision_water, vision_verdict from public.meter_readings where property_id = :P order by recorded_at) to stdout with csv header;
\echo @@cleaning_sessions
copy (select left(id::text, 8) id, cleaning_type, cleaned_at, checkin_date, checkout_date, nights_stayed, left(submitted_by_user_id::text, 8) submitted_by_user_id, fee_amount, fee_paid_at, left(fee_txn_id::text, 8) fee_txn_id, left(pay_request_id::text, 8) pay_request_id, is_complete, issue_count, created_at from public.cleaning_sessions where property_id = :P order by cleaned_at) to stdout with csv header;
\echo @@transactions
copy (select left(id::text, 8) id, txn_type, category, status, source, transaction_date, gross_amount, payment_method, income_stage, left(reservation_id::text, 8) reservation_id, left(booking_id::text, 8) booking_id, case when external_ref is null then null when source in ('bill') then external_ref when source in ('airbnb', 'airbnb_email', 'airbnb_payout_email') then external_ref else split_part(external_ref, ':', 1) || ':' || left(md5(external_ref), 8) end external_ref, hidden_at is not null hidden, archived_at is not null archived, (ocr_raw ->> 's134_incomplete') incomplete, created_at from public.transactions where property_id = :P order by transaction_date, created_at) to stdout with csv header;
\echo @@airbnb_reservations
copy (select left(id::text, 8) id, confirmation_code, source, status, left(guest_id::text, 8) guest_id, checkin_date, checkout_date, nights, guest_paid, host_service_fee, host_payout, payout_amount, payout_date, cancelled_at, created_at from public.airbnb_reservations where property_id = :P order by checkin_date) to stdout with csv header;
\echo @@airbnb_transactions
copy (select left(id::text, 8) id, row_type, txn_date, confirmation_code, booking_date, start_date, end_date, nights, amount, paid_out, service_fee, cleaning_fee, gross_earnings from public.airbnb_transactions where property_id = :P order by txn_date) to stdout with csv header;
\echo @@booking_inquiries
copy (select left(id::text, 8) id, status, source, channel, checkin_date, checkout_date, nights, total_amount, deposit_amount, security_deposit_required, left(guest_id::text, 8) guest_id, submitted_at, coalesce(guest_name, '') ~* '^synthetic' made_up from public.booking_inquiries where property_id = :P order by checkin_date) to stdout with csv header;
\echo @@booking_adjustments
copy (select left(id::text, 8) id, left(booking_id::text, 8) booking_id, left(change_id::text, 8) change_id, kind, amount_delta, nights_delta, policy_clause, is_extra, left(reverses_id::text, 8) reverses_id, created_at from public.booking_adjustments where property_id = :P order by created_at) to stdout with csv header;
\echo @@booking_payments
copy (select left(id::text, 8) id, left(booking_id::text, 8) booking_id, kind, direction, amount, method, received_on, voided_at, created_at from public.booking_payments where property_id = :P order by created_at) to stdout with csv header;
\echo @@calendar_events
copy (select left(id::text, 8) id, left(md5(uid), 8) uid, source, status, checkin_date, checkout_date, nights, left(linked_reservation_id::text, 8) linked_reservation_id, recon_status, block_reason, block_reason_source, checkin_time, checkout_time from public.calendar_events where property_id = :P order by checkin_date) to stdout with csv header;
\echo @@staff_pay_requests
copy (select left(q.id::text, 8) id, left(q.payee_user_id::text, 8) payee_user_id, q.status, q.total_amount, q.proof_amount, q.created_at, q.paid_at, q.cancelled_at, (select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('kind', l ->> 'kind', 'date', l ->> 'date', 'type', l ->> 'type', 'amount', l -> 'amount', 'base', l -> 'base', 'transport', l -> 'transport', 'checkout_date', l ->> 'checkout_date', 's', left(l ->> 'session_id', 8), 'c', left(l ->> 'claim_id', 8)))) from jsonb_array_elements(q.lines) l) lines from public.staff_pay_requests q where q.property_id = :P order by q.created_at) to stdout with csv header;
\echo @@cleaning_expense_claims
copy (select left(id::text, 8) id, left(submitted_by_user_id::text, 8) submitted_by_user_id, expense_date, amount, status, left(pay_request_id::text, 8) pay_request_id, created_at from public.cleaning_expense_claims where property_id = :P order by created_at) to stdout with csv header;
\echo @@cleaner_rate_schedule
copy (select effective_from, regular_rate, general_rate, transport_rate, created_at from public.cleaner_rate_schedule where property_id = :P order by effective_from) to stdout with csv header;
\echo @@staff_role_pay_rates
copy (select role, effective_from, rate, created_at from public.staff_role_pay_rates where property_id = :P order by effective_from) to stdout with csv header;
\echo @@supplies_handoffs
copy (select left(id::text, 8) id, left(handed_by::text, 8) handed_by, handed_at, left(pay_request_id::text, 8) pay_request_id, paid_at, left(paid_txn_id::text, 8) paid_txn_id from public.supplies_handoffs where property_id = :P order by handed_at) to stdout with csv header;
\echo @@staff
copy (select left(user_id::text, 8) user_id, role, disabled_at is not null disabled from public.staff_access_profiles order by role) to stdout with csv header;
\echo @@inventory_items
copy (select left(id::text, 8) id, name, category, unit, qty_on_hand, reorder_below, is_consumable, is_active, is_optional, is_critical, unit_cost, consumption_per_booking, units_per_purchase, par_qty, usage_state, movement_controlled_at from public.inventory_items where property_id = :P order by name) to stdout with csv header;
\echo @@inventory_usage
copy (select left(u.id::text, 8) id, left(u.item_id::text, 8) item_id, u.used_qty, u.session_date, left(u.cleaning_session_id::text, 8) cleaning_session_id, u.undone_at, u.undone_qty, u.removed_qty, u.created_at from public.inventory_usage u join public.inventory_items i on i.id = u.item_id where i.property_id = :P and u.session_date >= date '2026-08-01' order by u.session_date, u.created_at) to stdout with csv header;
\echo @@inventory_purchases
copy (select left(p.id::text, 8) id, left(p.item_id::text, 8) item_id, p.purchased_at, p.qty, p.unit_cost, p.total_cost, p.units_per_purchase, left(p.transaction_id::text, 8) transaction_id, left(md5(p.expense_group), 8) expense_group, p.created_at from public.inventory_purchases p join public.inventory_items i on i.id = p.item_id where i.property_id = :P order by p.purchased_at) to stdout with csv header;
\echo @@ops_notices
copy (select left(id::text, 8) id, notice_type, effective_date, duration_hours, is_active, source, lower(coalesce(title, '') || ' ' || coalesce(description, '')) ~ '\m(internet|wi-?fi|fiber|fibre|pldt|converge|modem|router)\M' internet_word from public.ops_notices where property_id = :P and effective_date >= date '2026-09-01' order by effective_date) to stdout with csv header;
\echo @@kpi_targets
copy (select monthly_net_target, set_at from public.kpi_targets where property_id = :P) to stdout with csv header;
\echo @@acct_settings
copy (select accounting_start from public.acct_settings where property_id = :P) to stdout with csv header;
\echo @@finance_reconciled_facts
copy (select fact_kind, date_trunc('month', fact_date)::date m, count(*) n, sum(reconciled_value) total from public.finance_reconciled_facts where property_id = :P group by 1, 2 order by 2, 1) to stdout with csv header;
\echo @@end
rollback;
