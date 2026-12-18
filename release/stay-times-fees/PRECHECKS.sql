-- stay_times_fees_20270117: read-only pre-checks for production, run BEFORE applying
-- supabase/migrations/20270117000000_stay_times_fees.sql (Stay_At_CascadeGSC PR #91). Selects only: no writes.
-- One row per check: name, ok, detail. Every row must be ok = true before the apply (13 rows).
-- md5 = md5 of prosrc with carriage returns removed (the same rule as the migration's guards).

with checks(seq, name, ok, detail) as (
  select 1, 'booking_folio is applied (ledger 20261227000000)',
         exists (select 1 from supabase_migrations.schema_migrations where version = '20261227000000'), 'the folio release this one builds on'
  union all
  select 2, 's139 is applied (ledger 20270116000000, the newest migration before this one)',
         exists (select 1 from supabase_migrations.schema_migrations where version = '20270116000000'), 'Staff 3.5.1 database part'
  union all
  select 3, 'stay_times_fees is not applied yet (ledger 20270117000000)',
         not exists (select 1 from supabase_migrations.schema_migrations where version = '20270117000000'), 'no ledger row'
  union all
  select 4, '_booking_policy_v1 is the booking_folio body',
         coalesce((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public._booking_policy_v1()')), 'missing') = '8781e11204ac6a34f917ce29636c8c47',
         'md5 ' || coalesce((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public._booking_policy_v1()')), 'missing')
  union all
  select 5, 'booking_policy_set_v1 is the booking_folio body',
         coalesce((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public.booking_policy_set_v1(text,jsonb,text)')), 'missing') = 'cc0b592a064efdce98935d680774273e',
         'md5 ' || coalesce((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public.booking_policy_set_v1(text,jsonb,text)')), 'missing')
  union all
  select 6, 'staff_booking_folio_v1 is the booking_folio body',
         coalesce((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public.staff_booking_folio_v1(uuid,uuid,text)')), 'missing') = 'f51ea7b6679d76fbcb46488bbfb71f0d',
         'md5 ' || coalesce((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public.staff_booking_folio_v1(uuid,uuid,text)')), 'missing')
  union all
  select 7, 'booking_adjustments takes kinds fee_early_checkin and fee_late_checkout',
         coalesce((select bool_or(pg_get_constraintdef(k.oid) like '%fee_early_checkin%') and bool_or(pg_get_constraintdef(k.oid) like '%fee_late_checkout%')
                     from pg_constraint k where k.conrelid = to_regclass('public.booking_adjustments')), false),
         coalesce(to_regclass('public.booking_adjustments')::text, 'booking_adjustments missing')
  union all
  select 8, 'the folio helpers the migration calls exist',
         (select bool_and(to_regprocedure(s) is not null) from unnest(array[
            'public._folio_adj_v1(uuid,uuid,text,numeric,integer,date,date,date,date,jsonb,text,text,uuid,uuid,text,uuid)', 'public._folio_sync_v1(uuid,text)',
            'public._folio_mark_v1(uuid)', 'public._folio_ensure_base_v1(uuid)', 'public._folio_role_v1(uuid,text)', 'public._folio_totals_json_v1(uuid)',
            'public._folio_money_v1(uuid)', 'public._booking_payment_totals_v1(uuid,boolean)', 'public.system_task_open_v1(uuid,text,text,text,text,text)',
            'public.current_staff_authorized(text,uuid)']) s),
         coalesce((select string_agg(s, ', ') from unnest(array[
            'public._folio_adj_v1(uuid,uuid,text,numeric,integer,date,date,date,date,jsonb,text,text,uuid,uuid,text,uuid)', 'public._folio_sync_v1(uuid,text)',
            'public._folio_mark_v1(uuid)', 'public._folio_ensure_base_v1(uuid)', 'public._folio_role_v1(uuid,text)', 'public._folio_totals_json_v1(uuid)',
            'public._folio_money_v1(uuid)', 'public._booking_payment_totals_v1(uuid,boolean)', 'public.system_task_open_v1(uuid,text,text,text,text,text)',
            'public.current_staff_authorized(text,uuid)']) s where to_regprocedure(s) is null), 'all 10 present')
  union all
  select 9, 'none of the release functions and no stay_time_changes table exist yet',
         to_regclass('public.stay_time_changes') is null and (select bool_and(to_regprocedure(s) is null) from unnest(array[
            'public._stay_house_time_v1(text)', 'public._stay_time_window_v1(date,date,text,uuid)', 'public._stay_extra_hours_v1(time,boolean)',
            'public.stay_time_quote_v1(date,date,uuid)', 'public.airbnb_stay_times_set_v1(uuid,date,date,time,time)',
            'public.booking_times_set_v1(uuid,text,time,time,text,text)', 'public.booking_payment_link_v1(uuid,uuid,text)', 'public._stay_time_fees_add_v1(uuid)',
            'public.fn_booking_payment_adjustment_guard()', 'public.fn_booking_stay_time_fees()', 'public.fn_calendar_direct_stay_times()']) s),
         coalesce(nullif(concat_ws(', ', to_regclass('public.stay_time_changes')::text, (select string_agg(s, ', ') from unnest(array[
            'public._stay_house_time_v1(text)', 'public._stay_time_window_v1(date,date,text,uuid)', 'public._stay_extra_hours_v1(time,boolean)',
            'public.stay_time_quote_v1(date,date,uuid)', 'public.airbnb_stay_times_set_v1(uuid,date,date,time,time)',
            'public.booking_times_set_v1(uuid,text,time,time,text,text)', 'public.booking_payment_link_v1(uuid,uuid,text)', 'public._stay_time_fees_add_v1(uuid)',
            'public.fn_booking_payment_adjustment_guard()', 'public.fn_booking_stay_time_fees()', 'public.fn_calendar_direct_stay_times()']) s
            where to_regprocedure(s) is not null)), ''), 'none present')
  union all
  select 10, 'none of the three release triggers exists yet',
         not exists (select 1 from pg_trigger where not tgisinternal and tgname in ('booking_add_stay_time_fees', 'calendar_direct_stay_times', 'booking_payment_adjustment_guard')),
         coalesce((select string_agg(tgname, ', ') from pg_trigger where not tgisinternal
                     and tgname in ('booking_add_stay_time_fees', 'calendar_direct_stay_times', 'booking_payment_adjustment_guard')), 'none present')
  union all
  select 11, 'the new columns do not exist yet',
         not exists (select 1 from information_schema.columns c where c.table_schema = 'public'
                       and ((c.table_name = 'booking_payments' and c.column_name in ('adjustment_id', 'adjustment_linked_by', 'adjustment_link_reason'))
                         or (c.table_name = 'booking_inquiries' and c.column_name in ('requested_checkin_time', 'requested_checkout_time')))),
         coalesce((select string_agg(c.table_name || '.' || c.column_name, ', ') from information_schema.columns c where c.table_schema = 'public'
                     and ((c.table_name = 'booking_payments' and c.column_name in ('adjustment_id', 'adjustment_linked_by', 'adjustment_link_reason'))
                       or (c.table_name = 'booking_inquiries' and c.column_name in ('requested_checkin_time', 'requested_checkout_time')))), 'none present')
  union all
  select 12, 'booking_confirmed_payment_first is on booking_inquiries (the fee trigger must run before it)',
         exists (select 1 from pg_trigger where tgname = 'booking_confirmed_payment_first' and tgrelid = to_regclass('public.booking_inquiries') and not tgisinternal),
         'trigger booking_confirmed_payment_first'
  union all
  select 13, 'calendar_events has checkin_time and checkout_time (time)',
         (select count(*) = 2 from information_schema.columns c where c.table_schema = 'public' and c.table_name = 'calendar_events'
            and c.column_name in ('checkin_time', 'checkout_time') and c.data_type like 'time%'),
         (select count(*)::text || ' of 2 columns' from information_schema.columns c where c.table_schema = 'public' and c.table_name = 'calendar_events'
            and c.column_name in ('checkin_time', 'checkout_time') and c.data_type like 'time%')
)
select name, ok, detail from checks order by seq;
