-- r6_server_20270129: read-only pre-checks for production, run BEFORE applying the five round 6 migrations
-- 20270128000700 (#124), 20270129000000 (#120), 20270129000100 (#122), 20270129000200 (#126), 20270129000300 (#129). Selects only: no writes.
-- Release-R6.ps1 wraps this file in "begin transaction read only; ... rollback;".
-- One row per check: name, ok, detail. Every row must be ok = true before the apply (21 rows).
-- Only counts, md5 sums, role words and yes/no are printed: no name, phone, chat id, address or row data leaves the database.
-- Rows 1 to 11 are stops (they repeat the migrations' own 55000 guards and needs, so a mismatch shows before any backup or apply).
-- Rows 12 to 21 are information only (always ok): the read-only checks of audit-dec22/RELEASE-CHECKS.md, kept with the run's log.

with
g(sig, md5_from, md5_to) as (
  values ('public.set_stay_staying_v1(uuid,text,text,text,integer,text,text)', 'e47ddac0bacc01e10614e48d280125d3', '9cf4de09ca5f31efa3f70ac362dc8cb6'),
         ('public.staff_stay_people_v1(text)', '4315b50d389c0ee39bd7ca0720c9d6a1', '32666b49c902e315598d4304744ee50d'),
         ('public.staff_guest_contact_v1(uuid)', '9a4f24ac5d48e4ae0c68e4967aa18710', 'bbe44998bbd707dbc80f5b4e1491b030'),
         ('public.staff_booking_folio_v1(uuid,uuid,text)', '26365ab47ff583a8d93e86b6ee6bdcd1', 'a1938dc312bf96b4760bc8267514187c')
),
f(sig, md5_from, md5_to) as (
  values ('public.staff_pay_candidates_v1()', 'd128fe18aa28ba1a411eb2cfe91c9724', '935b74f720334b8f7879cec41eabbaf7'),
         ('public.staff_pay_admin_list_v1()', 'e95f0323cd81df86f6ae324e84d42682', 'ae47d0544e8a342ee7cbda9e298d530a'),
         ('public.staff_pay_request_create_v2(jsonb,uuid[],jsonb,jsonb,text)', 'd6395703742f48d512c76b8894c33366', '0dd31b0bf7cb465bf05142cce917f28f'),
         ('public.staff_pay_admin_create_v2(uuid,jsonb,uuid[],jsonb,text)', '54eddd292a0a6170d53582fc7b8f5c58', 'd5abaa5dcd4eed8a852c93f5e5988dd6')
),
ga as (
  select count(*) filter (where x.live = x.md5_from) as ok,
         string_agg(split_part(x.sig, '(', 1) || ' ' || coalesce(x.live, 'missing'), ', ') filter (where x.live is distinct from x.md5_from) as bad
  from (select g.sig, g.md5_from, (select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure(g.sig)) as live from g) x
),
fa as (
  select count(*) filter (where x.live = x.md5_from) as ok,
         string_agg(split_part(x.sig, '(', 1) || ' ' || coalesce(x.live, 'missing'), ', ') filter (where x.live is distinct from x.md5_from) as bad
  from (select f.sig, f.md5_from, (select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure(f.sig)) as live from f) x
),
t as (
  select count(*) as have
  from unnest(array['public.cleaning_sessions', 'public.staff_pay_requests', 'public.stay_staying', 'public.stay_staying_history', 'public.guest_companions',
                    'public.guest_profile_details', 'public.guests', 'public.calendar_events', 'public.calendar_sync_log', 'public.staff_details',
                    'public.cleaning_expense_claims', 'public.staff_push_subscriptions', 'public.staff_access_profiles', 'public.staff_role_pay_rates']) as x(rel)
  where to_regclass(x.rel) is not null
),
fn as (
  select count(*) as have
  from unnest(array['public.current_staff_authorized(text,uuid)', 'public.staff_access_allowed(text,text,timestamptz,text)', 'public.r5_caller_role_v1()',
                    'public.r5_report_next_stay_v1(uuid,date,timestamptz,text)', 'public.staff_push_claim_v1(text)', 'public.staff_push_inbox_recipients_v1()',
                    'public.try_uuid(text)', 'public.get_missed_cleanings(uuid,integer)']) as x(sig)
  where to_regprocedure(x.sig) is not null
),
c as (
  select count(*) as have
  from information_schema.columns
  where table_schema = 'public' and table_name = 'cleaning_sessions' and column_name in ('fee_amount', 'checkout_date', 'fee_paid_at', 'pay_request_id', 'cleaning_type', 'property_id')
),
checks(seq, name, ok, detail) as (
  select 1, 'r6_server_20270129 is not applied yet (no ledger row 20270128000700, 20270129000000..0300; no staff_pay_history_v1)',
         not exists (select 1 from supabase_migrations.schema_migrations where version in ('20270128000700', '20270129000000', '20270129000100', '20270129000200', '20270129000300'))
         and to_regprocedure('public.staff_pay_history_v1(date)') is null,
         (select count(*)::text || ' of 5 ledger rows' from supabase_migrations.schema_migrations where version in ('20270128000700', '20270129000000', '20270129000100', '20270129000200', '20270129000300'))
  union all
  select 2, 'round 5 is complete in the ledger (20270128000000..0600, the server release and its data step)',
         (select count(*) from supabase_migrations.schema_migrations where version in ('20270128000000', '20270128000100', '20270128000200', '20270128000300', '20270128000400', '20270128000500', '20270128000600')) = 7,
         (select count(*)::text || ' of 7 ledger rows' from supabase_migrations.schema_migrations where version in ('20270128000000', '20270128000100', '20270128000200', '20270128000300', '20270128000400', '20270128000500', '20270128000600'))
  union all
  select 3, 'the 14 tables the migrations read or extend exist', t.have = 14, t.have::text || ' of 14 present' from t
  union all
  select 4, 'the 8 existing functions the migrations and the new edge functions call exist', fn.have = 8, fn.have::text || ' of 8 present' from fn
  union all
  select 5, 'cleaning_sessions has the 6 columns the one-fee trigger and the report photos read', c.have = 6, c.have::text || ' of 6 present' from c
  union all
  select 6, 'the 4 bodies the audit migration patches are the known bodies (md5 guards of 20270129000100)',
         ga.ok = 4, ga.ok::text || ' of 4 match' || coalesce('; not matching: ' || ga.bad, '') from ga
  union all
  select 7, 'get_missed_cleanings(uuid) is absent or the known old body the audit migration drops (md5 a313ac7f)',
         coalesce((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public.get_missed_cleanings(uuid)')), 'a313ac7f45ab254db7314098021f16c0') = 'a313ac7f45ab254db7314098021f16c0',
         coalesce((select 'present, md5 ' || md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public.get_missed_cleanings(uuid)')), 'absent')
  union all
  select 8, 'the 4 pay bodies the one-fee migration patches are the known bodies (md5 guards of 20270129000200)',
         fa.ok = 4, fa.ok::text || ' of 4 match' || coalesce('; not matching: ' || fa.bad, '') from fa
  union all
  select 9, 'cleaning_report_v1 and cleaning_reports_v1 are the r5 bodies the report photos migration re-creates (md5 9fe5e5ab, 91d4ca07)',
         coalesce((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public.cleaning_report_v1(uuid)')) = '9fe5e5abd1c08f4f1e8d44cb061f469f', false)
         and coalesce((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public.cleaning_reports_v1(text,integer)')) = '91d4ca07e06e0774ecca042f74924da4', false),
         'cleaning_report_v1 ' || coalesce((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public.cleaning_report_v1(uuid)')), 'missing')
           || ', cleaning_reports_v1 ' || coalesce((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public.cleaning_reports_v1(text,integer)')), 'missing')
  union all
  select 10, 'the storage rule cleaning_photos_ops_read exists (the audit migration narrows it with alter policy)',
         exists (select 1 from pg_policy where polname = 'cleaning_photos_ops_read'),
         case when exists (select 1 from pg_policy where polname = 'cleaning_photos_ops_read') then 'present' else 'missing' end
  union all
  select 11, 'no airbnb-block functions exist yet (the alert migration creates them)',
         to_regprocedure('public.airbnb_block_gaps_v1()') is null and to_regprocedure('public.airbnb_block_push_v1()') is null,
         case when to_regprocedure('public.airbnb_block_gaps_v1()') is null then 'absent' else 'already present' end
  union all
  select 12, 'info: pg_cron and the vault secret cascade_cron_shared_secret (without both the hourly Airbnb block alert never calls its function)',
         true,
         'pg_cron ' || case when to_regclass('cron.job') is null then 'absent' else 'present' end || ', vault secret '
           || case when to_regclass('vault.secrets') is null then 'no vault'
                   else (xpath('/row/c/text()', query_to_xml('select count(*) as c from vault.secrets where name = ''cascade_cron_shared_secret''', false, true, '')))[1]::text || ' row(s)' end
  union all
  select 13, 'info (release check 1): get_missed_cleanings versions (2 before the release, 1 after) and the missed-cleaning job',
         true,
         (select count(*)::text from pg_proc where proname = 'get_missed_cleanings' and pronamespace = 'public'::regnamespace) || ' versions; '
           || coalesce((select string_agg(job_name || ' last ok ' || coalesce(last_succeeded_at::text, 'never') || ', failures in a row ' || consecutive_failures, '; ') from public.job_heartbeats where job_name like '%missed%'), 'no missed job heartbeat')
  union all
  select 14, 'info (release check 2): supplies or laundry pay rate rows (0: supplies shows no rate until one is set in Pay rates)',
         true, (select count(*)::text from public.staff_role_pay_rates)
  union all
  select 15, 'info (release check 3): active accounts by role (finance above 0 makes the upload-photo fix matter)',
         true, coalesce((select string_agg(x.role || ' ' || x.n, ', ' order by x.role) from (select role::text as role, count(*)::text as n from public.staff_access_profiles where disabled_at is null group by role) x), 'none')
  union all
  select 16, 'info (release check 4): pay requests and bills opened more than a day ago and still paying (0 expected)',
         true,
         'requests ' || (select count(*)::text from public.staff_pay_requests where status = 'paying' and coalesce(paying_at, updated_at) < now() - interval '1 day')
           || ', bills ' || (select count(*)::text from public.utility_bills where status = 'paying' and coalesce(paying_at, updated_at) < now() - interval '1 day')
  union all
  select 17, 'info (release check 5): requests cancelled by a failed Finance message, and expense claims entered twice (0 expected)',
         true,
         'cancelled ' || (select count(*)::text from public.staff_pay_requests where status = 'cancelled' and cancelled_by_name ilike 'system%')
           || ', claims twice ' || (select count(*)::text from (select 1 from public.cleaning_expense_claims where status not in ('rejected', 'cancelled') group by submitted_by_user_id, expense_date, description, amount having count(*) > 1) y)
  union all
  select 18, 'info (release check 6): guests whose typed phone differs from the booking phone (Call uses the typed one after the audit fix)',
         true,
         (select count(*)::text from public.guests g join public.guest_profile_details d on d.guest_id = g.id
           where nullif(btrim(d.contact_number), '') is not null
             and right(regexp_replace(coalesce(g.phone, ''), '\D', '', 'g'), 10) <> right(regexp_replace(d.contact_number, '\D', '', 'g'), 10))
  union all
  select 19, 'info (release checks 7 and 8): direct stays kept in the Airbnb table, and stays with two cleaning reports (each may have earned a fee before the rule)',
         true,
         'DIRECT rows ' || (select count(*)::text from public.airbnb_reservations where confirmation_code like 'DIRECT:%')
           || ', stays with two reports ' || (select count(*)::text from (select 1 from public.cleaning_sessions where checkout_date is not null group by property_id, checkin_date, checkout_date, cleaning_type having count(*) > 1) x)
  union all
  select 20, 'info (release check 9): paid requests with no screenshot kept, and owner drawings in the ledger',
         true,
         'paid no screenshot ' || (select count(*)::text from public.staff_pay_requests where status = 'paid' and proof_path is null)
           || ', drawings ' || (select count(*)::text from public.transactions where txn_type::text = 'drawing' or category::text ilike '%drawing%')
  union all
  select 21, 'info (release check 10): the cleaning-photos read rule before the release (read_operations only; read_finance and inspect_cleaning after)',
         true,
         coalesce((select max(pg_get_expr(polqual, polrelid)) from pg_policy where polname = 'cleaning_photos_ops_read'), 'not found')
)
select name, ok, detail from checks order by seq;
