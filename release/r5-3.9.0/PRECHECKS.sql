-- r5_server_20270128: read-only pre-checks for production, run BEFORE applying the five migrations
-- supabase/migrations/20270128000000..20270128000400 (Stay_At_CascadeGSC PR #112). Selects only: no writes.
-- Release-R5.ps1 wraps this file in "begin transaction read only; ... rollback;".
-- One row per check: name, ok, detail. Every row must be ok = true before the apply (12 rows).
-- Only counts, md5 sums and yes/no are printed: no name, phone, chat id, address or row data leaves the database.
-- Rows 9 to 12 are information only (always ok).
-- Rows 4 to 7 repeat the migrations' own 55000 guards (a migration that meets a body it does not know stops with nothing changed;
-- here the same thing shows before any backup or apply is made).

with
d as (
  select
    replace(coalesce(pg_get_functiondef(to_regprocedure('public.staff_pay_candidates_v1()')), ''), chr(13), '') as cand,
    replace(coalesce(pg_get_functiondef(to_regprocedure('public.staff_pay_request_create_v2(jsonb,uuid[],jsonb,jsonb,text)')), ''), chr(13), '') as crea,
    replace(coalesce(pg_get_functiondef(to_regprocedure('public.staff_pay_settle_v1(uuid,bigint,text,text,jsonb)')), ''), chr(13), '') as settle,
    replace(coalesce(pg_get_functiondef(to_regprocedure('public.admin_pay_rates_v1(uuid)')), ''), chr(13), '') as rates
),
k as (
  select
    '  if v_uid is null or not public.current_staff_authorized(''submit_cleaning'', c_prop) then'::text as gate,
    '    elsif v_l->>''kind'' is distinct from ''advance'' then'::text as s1,
    '    else -- S94 advance:'::text as s2,
    '''history'', v_hist);'::text as hist,
    '-- r5 laundry'::text as mark
),
n as (
  select
    (length(d.cand) - length(replace(d.cand, k.gate, ''))) / length(k.gate) as cand_gate,
    (length(d.crea) - length(replace(d.crea, k.gate, ''))) / length(k.gate) as crea_gate,
    (length(d.settle) - length(replace(d.settle, k.s1, ''))) / length(k.s1) as settle_s1,
    (length(d.settle) - length(replace(d.settle, k.s2, ''))) / length(k.s2) as settle_s2,
    (length(d.rates) - length(replace(d.rates, k.hist, ''))) / length(k.hist) as rates_hist,
    (position(k.mark in d.cand) > 0)::int + (position(k.mark in d.crea) > 0)::int + (position(k.mark in d.settle) > 0)::int + (position(k.mark in d.rates) > 0)::int as marked,
    (d.cand <> '')::int + (d.crea <> '')::int + (d.settle <> '')::int + (d.rates <> '')::int as present
  from d, k
),
t as (
  select count(*) as have
  from unnest(array['public.stay_staying', 'public.stay_staying_history', 'public.guest_companions', 'public.app_settings', 'public.cleaning_sessions',
                    'public.staff_pay_requests', 'public.transactions', 'public.properties', 'public.calendar_events', 'public.staff_access_profiles',
                    'public.staff_property_access', 'public.guests', 'public.employees', 'public.staff_details', 'public.meter_readings',
                    'public.guest_profile_details', 'public.staff_push_subscriptions']) as x(rel)
  where to_regclass(x.rel) is not null
),
f as (
  select count(distinct p.proname) as have
  from pg_proc p
  where p.pronamespace = 'public'::regnamespace
    and p.proname in ('current_staff_authorized', 'staff_access_allowed', 'staff_current_next_stays_v1', 'staff_stay_guest_id_v1', 'staff_redact_v1',
                      'manila_today', 'staff_may_see_guest_id_v1', 'admin_require', 'admin_audit_row_v1', 'admin_audit_context_v1',
                      'staff_push_claim_v1', 'staff_push_role_recipients_v1', 'staff_pay_notice_v1', 'telegram_staff_pay_step_v1')
),
checks(seq, name, ok, detail) as (
  select 1, 'r5_server_20270128 is not applied yet (no ledger row 20270128000000..0400, no staff_names_v2)',
         not exists (select 1 from supabase_migrations.schema_migrations where version in ('20270128000000', '20270128000100', '20270128000200', '20270128000300', '20270128000400'))
         and to_regprocedure('public.staff_names_v2()') is null,
         (select count(*)::text || ' of 5 ledger rows' from supabase_migrations.schema_migrations where version in ('20270128000000', '20270128000100', '20270128000200', '20270128000300', '20270128000400'))
  union all
  select 2, 'the 17 tables the five migrations read or extend exist (stays, companions, app_settings, cleaning, pay, push subscriptions)',
         t.have = 17, t.have::text || ' of 17 present' from t
  union all
  select 3, 'the 14 existing functions the migrations and notify-cleaner-payment call exist',
         f.have = 14, f.have::text || ' of 14 present' from f
  union all
  select 4, 'staff_signin_list_v2 is the s89 body the staff names migration replaces (md5 guard)',
         coalesce((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public.staff_signin_list_v2()')) = '903c4e6b40fa2d24aa42f0fb14789797', false),
         coalesce((select 'md5 ' || md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public.staff_signin_list_v2()')), 'missing')
  union all
  select 5, 'staff_primary_id_path_v1 is the 20261005120000 body the who-is-staying migration replaces (md5 guard)',
         coalesce((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public.staff_primary_id_path_v1(uuid)')) = '16524051ea4b9fde853a8f0226433125', false),
         coalesce((select 'md5 ' || md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public.staff_primary_id_path_v1(uuid)')), 'missing')
  union all
  select 6, 'stay_staying_history_action_check is the s120 list (set, accept, reject, suggest, count)',
         coalesce((select pg_get_constraintdef(c.oid) from pg_constraint c where c.conrelid = to_regclass('public.stay_staying_history') and c.conname = 'stay_staying_history_action_check')
                  = 'CHECK ((action = ANY (ARRAY[''set''::text, ''accept''::text, ''reject''::text, ''suggest''::text, ''count''::text])))', false),
         case when exists (select 1 from pg_constraint c where c.conrelid = to_regclass('public.stay_staying_history') and c.conname = 'stay_staying_history_action_check') then 'present' else 'missing' end
  union all
  select 7, 'the four pay functions carry each anchor the laundry pay patch needs exactly once, and no r5 mark yet',
         n.present = 4 and n.cand_gate = 1 and n.crea_gate = 1 and n.settle_s1 = 1 and n.settle_s2 = 1 and n.rates_hist = 1 and n.marked = 0,
         'present ' || n.present || '/4, candidates gate ' || n.cand_gate || ', create gate ' || n.crea_gate || ', settle anchors ' || n.settle_s1 || '+' || n.settle_s2
           || ', rates history key ' || n.rates_hist || ', r5 marks ' || n.marked from n
  union all
  select 8, 'app_settings has row level security on (the four new keys get restrictive anon closers)',
         coalesce((select c.relrowsecurity from pg_class c where c.oid = to_regclass('public.app_settings')), false),
         case when coalesce((select c.relrowsecurity from pg_class c where c.oid = to_regclass('public.app_settings')), false) then 'on' else 'off or missing' end
  union all
  select 9, 'info: the four house keys already in app_settings (the migration seeds only the absent ones)',
         true,
         (select count(*)::text || ' of 4 present' from public.app_settings where key in ('tg_ops_chat', 'tg_finance_chat', 'house_address', 'house_area'))
  union all
  select 10, 'info: the private bucket guest-faces (made by the who-is-staying migration)',
         true,
         case when exists (select 1 from storage.buckets where id = 'guest-faces') then 'already exists (the migration sets it private with the 2 MB / image limits)' else 'absent (made by the migration)' end
  union all
  select 11, 'info: the newest migration in the production ledger (the PR chain was rehearsed up to 20270127000000)',
         true,
         coalesce((select max(version) from supabase_migrations.schema_migrations), 'none')
  union all
  select 12, 'info: laundry pay rates (the laundry asks answer no_rate until the owner sets a rate in the app)',
         true,
         case when to_regclass('public.staff_role_pay_rates') is null then 'no rate table yet (made by the laundry pay migration)' else 'rate table already exists' end
)
select name, ok, detail from checks order by seq;
