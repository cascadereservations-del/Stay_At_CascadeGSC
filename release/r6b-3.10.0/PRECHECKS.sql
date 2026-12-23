-- r6b_server_20270129: read-only pre-checks for production, run BEFORE applying the round 6 set B migration
-- 20270129000400_r6b_problem_pay_lines.sql (Stay_At_CascadeGSC #130). Selects only: no writes.
-- Release-R6b.ps1 wraps this file in "begin transaction read only; ... rollback;".
-- One row per check: name, ok, detail. Every row must be ok = true before the apply (12 rows).
-- Only counts, md5 sums, role words and yes/no are printed: no name, phone, chat id, address or row data leaves the database.
-- Rows 1 to 9 are stops (they repeat the migration's own 55000 guards and needs, so a mismatch shows before any backup or apply).
-- Rows 10 to 12 are information only (always ok), kept with the run's log.
--
-- The md5 guards of #130 (the migration accepts each pay read only over these bodies):
--   staff_pay_admin_list_v1()   e95f0323cd81df86f6ae324e84d42682 (before PR 126), ae47d0544e8a342ee7cbda9e298d530a (PR 126, live since go-live 1),
--                               7a919ad3b98c3a3b1d00e9ee92ca4870 (this release's own body)
--   staff_pay_history_v1(date)  687e4299806a6980cb8053b3171f7187 (PR 124), 85404cd944ad8430f59f6f2f79d1a116 (PR 129, live since go-live 1),
--                               23230bc91c4283c299a3d18284715ad7 (this release's own body)
-- Before the apply production must hold the go-live 1 bodies exactly: ae47d054 and 85404cd9 (rows 7 and 8).

with
t as (
  select count(*) as have
  from unnest(array['public.work_orders', 'public.staff_pay_requests', 'public.calendar_events', 'public.cleaning_sessions', 'public.staff_access_profiles']) as x(rel)
  where to_regclass(x.rel) is not null
),
fn as (
  select count(*) as have
  from unnest(array['public.current_staff_authorized(text,uuid)', 'public.staff_display_name_v1(uuid)', 'public.r5_caller_role_v1()', 'public.r5_role_label_v1(text)',
                    'public.manila_today()']) as x(sig)
  where to_regprocedure(x.sig) is not null
),
c as (
  select count(*) as have
  from information_schema.columns
  where table_schema = 'public'
    and ((table_name = 'cleaning_sessions' and column_name in ('fee_amount', 'checkout_date', 'checkin_date', 'property_id'))
      or (table_name = 'calendar_events' and column_name in ('checkin_date', 'checkout_date', 'status', 'guest_name', 'property_id')))
),
w as (
  select count(*) as have
  from information_schema.columns
  where table_schema = 'public' and table_name = 'work_orders'
    and column_name in ('property_id', 'source_kind', 'source_ref', 'title', 'description', 'priority', 'blocks_arrival', 'due_at', 'status', 'evidence', 'created_by', 'idempotency_key')
),
checks(seq, name, ok, detail) as (
  select 1, 'r6b_server_20270129 is not applied yet (no ledger row 20270129000400; no staff_problem_report_v1, no r6b_pay_line_stay_v1)',
         not exists (select 1 from supabase_migrations.schema_migrations where version = '20270129000400')
         and to_regprocedure('public.staff_problem_report_v1(uuid,text,boolean,text,text)') is null
         and to_regprocedure('public.r6b_pay_line_stay_v1(uuid,jsonb)') is null,
         (select count(*)::text || ' of 1 ledger row' from supabase_migrations.schema_migrations where version = '20270129000400')
           || ', staff_problem_report_v1 ' || case when to_regprocedure('public.staff_problem_report_v1(uuid,text,boolean,text,text)') is null then 'absent' else 'present' end
  union all
  select 2, 'go-live 1 (r6_server_20270129) is complete in the ledger (20270128000700, 20270129000000..0300)',
         (select count(*) from supabase_migrations.schema_migrations where version in ('20270128000700', '20270129000000', '20270129000100', '20270129000200', '20270129000300')) = 5,
         (select count(*)::text || ' of 5 ledger rows' from supabase_migrations.schema_migrations where version in ('20270128000700', '20270129000000', '20270129000100', '20270129000200', '20270129000300'))
  union all
  select 3, 'round 5 is complete in the ledger (20270128000000..0600)',
         (select count(*) from supabase_migrations.schema_migrations where version in ('20270128000000', '20270128000100', '20270128000200', '20270128000300', '20270128000400', '20270128000500', '20270128000600')) = 7,
         (select count(*)::text || ' of 7 ledger rows' from supabase_migrations.schema_migrations where version in ('20270128000000', '20270128000100', '20270128000200', '20270128000300', '20270128000400', '20270128000500', '20270128000600'))
  union all
  select 4, 'the 5 tables the migration reads or writes exist', t.have = 5, t.have::text || ' of 5 present' from t
  union all
  select 5, 'the 5 existing functions the migration calls exist, and tasks_list_v1 (the Needs you feed that lists open work orders)',
         fn.have = 5 and exists (select 1 from pg_proc where proname = 'tasks_list_v1' and pronamespace = 'public'::regnamespace),
         fn.have::text || ' of 5 present, tasks_list_v1 ' || case when exists (select 1 from pg_proc where proname = 'tasks_list_v1' and pronamespace = 'public'::regnamespace) then 'present' else 'missing' end from fn
  union all
  select 6, 'cleaning_sessions and calendar_events have the 9 columns the pay line stay reads', c.have = 9, c.have::text || ' of 9 present' from c
  union all
  select 7, 'staff_pay_admin_list_v1 is the go-live 1 body (md5 guard of 20270129000400: ae47d054, PR 126)',
         coalesce((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public.staff_pay_admin_list_v1()')) = 'ae47d0544e8a342ee7cbda9e298d530a', false),
         coalesce((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public.staff_pay_admin_list_v1()')), 'missing')
  union all
  select 8, 'staff_pay_history_v1 is the go-live 1 body (md5 guard of 20270129000400: 85404cd9, PR 129)',
         coalesce((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public.staff_pay_history_v1(date)')) = '85404cd944ad8430f59f6f2f79d1a116', false),
         coalesce((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public.staff_pay_history_v1(date)')), 'missing')
  union all
  select 9, 'work_orders has the 12 columns Report a problem writes, takes source_kind cleaning_issue, and idempotency_key is unique',
         w.have = 12
         and exists (select 1 from pg_constraint where conrelid = to_regclass('public.work_orders') and contype = 'c' and pg_get_constraintdef(oid) like '%source_kind%' and pg_get_constraintdef(oid) like '%cleaning_issue%')
         and exists (select 1 from pg_constraint where conrelid = to_regclass('public.work_orders') and contype = 'u' and pg_get_constraintdef(oid) like '%idempotency_key%'),
         w.have::text || ' of 12 columns' from w
  union all
  select 10, 'info: open work orders now (Needs you lists them; after the release each Report a problem adds one, source cleaning_issue)',
         true,
         'open ' || (select count(*)::text from public.work_orders where status in ('open', 'in_progress', 'awaiting_external'))
           || ', of which cleaning_issue ' || (select count(*)::text from public.work_orders where status in ('open', 'in_progress', 'awaiting_external') and source_kind = 'cleaning_issue')
  union all
  select 11, 'info: pay requests waiting or paying (their lines gain transport, receipt and stay dates after the release)',
         true,
         'requested ' || (select count(*)::text from public.staff_pay_requests where status = 'requested')
           || ', paying ' || (select count(*)::text from public.staff_pay_requests where status = 'paying')
  union all
  select 12, 'info: active accounts by role (cleaner, supplies, inspector, owner and admin may report a problem)',
         true, coalesce((select string_agg(x.role || ' ' || x.n, ', ' order by x.role) from (select role::text as role, count(*)::text as n from public.staff_access_profiles where disabled_at is null group by role) x), 'none')
  union all
  select 13, 'info: check-outs of the last 7 days with no cleaning report (the missing-report notice lists them; its first push goes to each active cleaner once, all dates in one)',
         true,
         coalesce((select string_agg(to_char(ce.checkout_date, 'Mon DD'), ', ' order by ce.checkout_date)
           from (select distinct ce.checkout_date from public.calendar_events ce
                  where ce.property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' and ce.status = 'confirmed'
                    and ce.checkout_date between (now() at time zone 'Asia/Manila')::date - 7 and (now() at time zone 'Asia/Manila')::date
                    and now() >= ((ce.checkout_date + time '16:00') at time zone 'Asia/Manila')
                    and not exists (select 1 from public.cleaning_sessions cs where cs.property_id = ce.property_id and coalesce(cs.cleaning_type, 'checkout') <> 'mid_stay'
                                     and (cs.checkout_date = ce.checkout_date or (cs.checkout_date is null and (cs.cleaned_at at time zone 'Asia/Manila')::date between ce.checkout_date and ce.checkout_date + 1)))
                    and not exists (select 1 from public.calendar_events nx where nx.property_id = ce.property_id and nx.status = 'confirmed' and nx.checkin_date = ce.checkout_date and nx.id <> ce.id
                                     and public.stay_same_guest_v1(ce.id, nx.id))) ce), 'none')
           || '; active cleaners ' || (select count(*)::text from public.staff_access_profiles where role = 'cleaner' and disabled_at is null)
)
select name, ok, detail from checks order by seq;
