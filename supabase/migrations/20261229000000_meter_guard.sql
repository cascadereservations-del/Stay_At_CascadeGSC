-- Meter guard (Lloyd 2026-12-02, D-354 / D-355 / D-461; plan docs/meter-guard-20261202/plan.md, contract docs/meter-guard-20261202/CONTRACT.md, lane M1 SQL).
-- Stop fake utility spikes: a reading is dated by when the meter was read, the reading chain is re-checked nightly, and issues become admin alerts. Nothing blocks or asks the cleaner.
--
--   meter_readings            + read_at timestamptz, read_at_source text (photo_exif | photo_file | checkout | typed), prev_reading_id uuid (FK, on delete set null),
--                               meter_notes text[] not null default '{}' (photo_time_off | same_as_last | back_to_back | late_entry).
--                               + CHECK on meter_flag = the eight values review_meter_reading_v1 allows (read from its live body 2026-12-02) plus null.
--   meter_counted_v1(meter_readings)   the ONE counted-reading rule: flag null / typed_accepted / estimated.
--   meter_chain_v1(uuid)      REPLACED (same columns): eligibility calls meter_counted_v1; cd falls back to read_at before recorded_at (a session's checkout day still wins).
--                             kpi_tab_v1, kpi_usage_months_v1, kpi_admin_bills_v1, utility_reading_warn_v1 and run_system_verifier_v1 V23 all read this chain, so they follow without being replaced.
--                             kpi_tab_v1 is NOT replaced: the live body (s115) holds no dating or counting of its own (the plan's s111 lines 70-80 were superseded by meter_chain_v1).
--   get_data_integrity_report REPLACED: the 3x-median spike rule (and the two medians) count only meter_counted_v1 rows; the spike detail gains read_at.
--   apply_verifier_run_v1     REPLACED: V24 (meter guard) added to the DAILY scope list so its findings auto-close (D-368); hourly list unchanged.
--   meter_guard_findings_v1(p_property_id uuid default null, p_now timestamptz default now())
--                             rows (reading_id, kind, severity, details jsonb) for meter_chain_broken (red), meter_photo_date, meter_same_number, meter_late_entry, meter_spike (yellow).
--                             Only rows with meter_flag null are raised (an admin flag, typed_accepted included, closes a finding). Windows: chain none, late / photo / same 30 days, spike 60 days.
--   Backfill (read_at, read_at_source, prev_reading_id) for every existing row: earliest meter photo time in cleaning_sessions.drive_files (photo_file), else the checkout day 12:00 Manila (checkout), else recorded_at (typed).
--                             A photo or checkout time later than the row's own recorded_at is never used. recorded_at itself is never touched. Each updated row writes one admin_audit_log row (reason set).
-- The 2 Jul reading (f0008292) is NOT corrected here (separate owner yes); V24 raises it.
-- Callers re-checked (ML-11): readers of meter_chain_v1 / get_data_integrity_report / apply_verifier_run_v1 are listed above; meter_flag writers (submit-cleaning, review_meter_reading_v1, meter_settle_estimates_v1, s104 guard) only write the allowed eight values.
-- Guard (55000, nothing changes): each replaced function must be the live body this was cut from (2026-12-02, md5 of prosrc with CR stripped) or this release's own body (a second run). Grants restated (ML-21).
-- Rollback: supabase/rollbacks/20261229_meter_guard.sql (restores the three function bodies and drops only what this release added).
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction (a failed read-back below rolls everything back).
-- Release order: this SQL first (columns are nullable or defaulted, old functions keep working), then submit-cleaning and system-verifier, then Staff 3.4.78.


-- 1. guard ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
do $$
declare r record; v_md5 text;
begin
  for r in select * from (values
    ('meter_chain_v1', '9a5ef2adfac8f698dea37eaf23dd370a', '20d71624b6b72598e72f258e46cdf164'),
    ('get_data_integrity_report', '5a60085c85c1b388d3154fa27e05771d', '84fff57d675b725667384ed240731890'),
    ('apply_verifier_run_v1', 'efc09d51a134419b8825e74a78d53345', '3c6f92c08cb44f6aa42208ebfa296ad7')
  ) as t(fn, live_md5, new_md5) loop
    select md5(replace(p.prosrc, E'\r', '')) into v_md5
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.proname = r.fn;
    if v_md5 is null then raise exception 'meter guard: public.% is missing' , r.fn using errcode = '55000'; end if;
    if v_md5 not in (r.live_md5, r.new_md5) then raise exception 'meter guard: public.% is not the body this release was cut from (md5 %)', r.fn, v_md5 using errcode = '55000'; end if;
  end loop;
end $$;

-- 2. columns and constraints ------------------------------------------------------------------------------------------------------------------------------------------------------------
alter table public.meter_readings
  add column if not exists read_at         timestamptz,
  add column if not exists read_at_source  text,
  add column if not exists prev_reading_id uuid,
  add column if not exists meter_notes     text[] not null default '{}';

do $$
begin
  if not exists (select 1 from pg_constraint where conrelid = 'public.meter_readings'::regclass and conname = 'meter_readings_read_at_source_check') then
    alter table public.meter_readings add constraint meter_readings_read_at_source_check
      check (read_at_source is null or read_at_source in ('photo_exif','photo_file','checkout','typed'));
  end if;
  if not exists (select 1 from pg_constraint where conrelid = 'public.meter_readings'::regclass and conname = 'meter_readings_meter_notes_check') then
    alter table public.meter_readings add constraint meter_readings_meter_notes_check
      check (meter_notes <@ array['photo_time_off','same_as_last','back_to_back','late_entry']::text[]);
  end if;
  if not exists (select 1 from pg_constraint where conrelid = 'public.meter_readings'::regclass and conname = 'meter_readings_prev_reading_fk') then
    alter table public.meter_readings add constraint meter_readings_prev_reading_fk
      foreign key (prev_reading_id) references public.meter_readings(id) on delete set null;
  end if;
  if not exists (select 1 from pg_constraint where conrelid = 'public.meter_readings'::regclass and conname = 'meter_readings_prev_not_self_check') then
    alter table public.meter_readings add constraint meter_readings_prev_not_self_check check (prev_reading_id is null or prev_reading_id <> id);
  end if;
  -- the eight values review_meter_reading_v1 allows (live body 2026-12-02); the 5 flags on live rows today are all inside this list
  if not exists (select 1 from pg_constraint where conrelid = 'public.meter_readings'::regclass and conname = 'meter_readings_meter_flag_check') then
    alter table public.meter_readings add constraint meter_readings_meter_flag_check
      check (meter_flag is null or meter_flag in ('first_reading','re_entry','misread','duplicate','under_review','estimate_pending','typed_accepted','estimated'));
  end if;
end $$;

create index if not exists meter_readings_prev_reading_idx on public.meter_readings (prev_reading_id) where prev_reading_id is not null;

-- 3. the one counted-reading rule ---------------------------------------------------------------------------------------------------------------------------------------------------------
create or replace function public.meter_counted_v1(m public.meter_readings)
returns boolean
language sql
immutable
set search_path to ''
as $fn$
  select m.meter_flag is null or m.meter_flag in ('typed_accepted', 'estimated')
$fn$;
revoke all on function public.meter_counted_v1(public.meter_readings) from public;
grant execute on function public.meter_counted_v1(public.meter_readings) to anon, authenticated, service_role;   -- get_data_integrity_report is SECURITY INVOKER and callable by these roles, so the rule it calls must be too (pure boolean rule, reads no table)

-- 4. backfill: when each existing reading was read, and which reading it followed ----------------------------------------------------------------------------------------------------------
select set_config('cascade.audit_reason', 'meter guard backfill (read_at, read_at_source, prev_reading_id), 2026-12-02', true);

with ra as (
  select m.id, m.property_id, m.recorded_at,
         coalesce(pt.t,
            case when cs.checkout_date is not null and ((cs.checkout_date + time '12:00') at time zone 'Asia/Manila') <= m.recorded_at
                 then ((cs.checkout_date + time '12:00') at time zone 'Asia/Manila') end,
            m.recorded_at) read_at,
         case when pt.t is not null then 'photo_file'
              when cs.checkout_date is not null and ((cs.checkout_date + time '12:00') at time zone 'Asia/Manila') <= m.recorded_at then 'checkout'
              else 'typed' end src,
         case when cs.checkout_date is not null and cs.checkout_date < (m.recorded_at at time zone 'Asia/Manila')::date then cs.checkout_date
              else (m.recorded_at at time zone 'Asia/Manila')::date end stay_key
    from public.meter_readings m left join public.cleaning_sessions cs on cs.id = m.session_id
    left join lateral (
          select min(q.t) t
            from (select case when pg_input_is_valid(x->>'taken_at', 'timestamptz') then (x->>'taken_at')::timestamptz end t
                    from jsonb_array_elements(case when jsonb_typeof(cs.drive_files) = 'array' then cs.drive_files else '[]'::jsonb end) x
                   where jsonb_typeof(x) = 'object' and (x->>'section') ilike '%meter%') q
           where q.t is not null and q.t <= m.recorded_at + interval '1 minute') pt on true
   where m.read_at is null
), allr as (   -- every row's stay order (the same key submit-cleaning chains by: the checkout day, never later than the recorded day) and counted flag
  select m.id, m.property_id, m.recorded_at, public.meter_counted_v1(m) counted,
         case when cs.checkout_date is not null and cs.checkout_date < (m.recorded_at at time zone 'Asia/Manila')::date then cs.checkout_date
              else (m.recorded_at at time zone 'Asia/Manila')::date end stay_key
    from public.meter_readings m left join public.cleaning_sessions cs on cs.id = m.session_id
), pv as (
  select r.id, (select p.id from allr p
                 where p.property_id = r.property_id and p.counted and p.id <> r.id
                   and (p.stay_key, p.recorded_at, p.id) < (r.stay_key, r.recorded_at, r.id)
                 order by p.stay_key desc, p.recorded_at desc, p.id desc limit 1) prev_id
    from ra r
)
update public.meter_readings m
   set read_at = ra.read_at, read_at_source = ra.src, prev_reading_id = coalesce(m.prev_reading_id, pv.prev_id)
  from ra join pv on pv.id = ra.id
 where m.id = ra.id;

-- 5. the shared chain, the integrity report, the verifier scope list -----------------------------------------------------------------------------------------------------------------------
create or replace function public.meter_chain_v1(p_property_id uuid)
 RETURNS TABLE(id uuid, recorded_at timestamp with time zone, checkout_date date, cd date, electric_prev numeric, electric_curr numeric, electric_delta numeric, water_delta numeric, meter_flag text, pc numeric, pcd date, chain_ok boolean)
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $fn$
  -- s115 (Opus ML-10): the ONE meter chain, shared by kpi_tab_v1 (counts chain_ok rows) and run_system_verifier_v1 V23 (raises the rows that are not chain_ok), so V23 reports exactly the readings the KPI leaves out.
  -- Eligible readings = the s111 filters: both prev > 0, both deltas >= 0, flag null / typed_accepted / estimated (a flagged misread is neither counted nor raised).
  -- meter guard (D-461): the counted rule is public.meter_counted_v1 (one rule for the KPI, V23, the spike report and V24); cd falls back to the READ day (read_at) before the recorded day. A session's checkout day still wins, as before.
  -- Order: electric_prev, checkout day, recorded_at, id. cd = the checkout day of the reading's cleaning session, the recorded Manila day only when it has none.
  -- pc / pcd = the previous eligible reading's end value / cd. chain_ok = first reading, or electric_prev = pc (otherwise an overlap or a gap).
  with r0 as (
    select mr.id, mr.recorded_at, mr.electric_prev, coalesce(mr.electric_curr, mr.electric_prev + mr.electric_delta) electric_curr, mr.electric_delta, mr.water_delta, mr.meter_flag, cs.checkout_date,
           coalesce(cs.checkout_date, (coalesce(mr.read_at, mr.recorded_at) at time zone 'Asia/Manila')::date) cd
      from public.meter_readings mr left join public.cleaning_sessions cs on cs.id = mr.session_id
     where mr.property_id = p_property_id
       and mr.electric_prev > 0 and mr.water_prev > 0 and mr.electric_delta >= 0 and mr.water_delta >= 0
       and public.meter_counted_v1(mr)
  ), e as (
    select r0.*, lag(r0.electric_curr) over w pc, lag(r0.cd) over w pcd
      from r0 window w as (order by r0.electric_prev, r0.cd, r0.recorded_at, r0.id)
  )
  select e.id, e.recorded_at, e.checkout_date, e.cd, e.electric_prev, e.electric_curr, e.electric_delta, e.water_delta, e.meter_flag, e.pc, e.pcd, (e.pc is null or e.electric_prev = e.pc)
    from e;
$fn$;
revoke all on function public.meter_chain_v1(uuid) from public, anon, authenticated, service_role;   -- live: postgres only

CREATE OR REPLACE FUNCTION public.get_data_integrity_report(p_property_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $fn$
DECLARE
  v_txn_dupe_groups int := 0;
  v_txn_dupe_rows   jsonb := '[]'::jsonb;
  v_txn_no_cat      int := 0;
  v_txn_no_payee    int := 0;
  v_meter_negative  jsonb := '[]'::jsonb;
  v_meter_neg_count int := 0;
  v_meter_spike     jsonb := '[]'::jsonb;
  v_meter_spike_cnt int := 0;
  v_e_median numeric;
  v_w_median numeric;
  v_resv_missing  int := 0;
  v_resv_mismatch int := 0;
  v_issues_total  int := 0;
BEGIN
  -- TRANSACTIONS: duplicate detection among non-void rows
  WITH g AS (
    SELECT transaction_date, gross_amount, COALESCE(payee_name,'') AS payee, txn_type,
           COUNT(*) AS n, jsonb_agg(id ORDER BY created_at) AS ids
    FROM public.transactions
    WHERE property_id = p_property_id AND status <> 'void'
    GROUP BY transaction_date, gross_amount, COALESCE(payee_name,''), txn_type
    HAVING COUNT(*) > 1
  )
  SELECT COUNT(*),
         COALESCE(jsonb_agg(jsonb_build_object(
           'date', transaction_date, 'amount', gross_amount,
           'payee', payee, 'type', txn_type, 'count', n, 'ids', ids
         ) ORDER BY n DESC), '[]'::jsonb)
  INTO v_txn_dupe_groups, v_txn_dupe_rows FROM g;

  SELECT COUNT(*) INTO v_txn_no_cat
  FROM public.transactions
  WHERE property_id = p_property_id AND status = 'confirmed' AND txn_type = 'expense'
    AND (category IS NULL OR category = '');

  SELECT COUNT(*) INTO v_txn_no_payee
  FROM public.transactions
  WHERE property_id = p_property_id AND status = 'confirmed' AND txn_type = 'expense'
    AND (payee_name IS NULL OR payee_name = '');

  -- METERS: negative deltas (meter ran backward / typo)
  SELECT COUNT(*),
         COALESCE(jsonb_agg(jsonb_build_object(
           'session_id', session_id, 'recorded_at', recorded_at,
           'electric_prev', electric_prev, 'electric_curr', electric_curr, 'electric_delta', electric_delta,
           'water_prev', water_prev, 'water_curr', water_curr, 'water_delta', water_delta
         ) ORDER BY recorded_at DESC), '[]'::jsonb)
  INTO v_meter_neg_count, v_meter_negative
  FROM public.meter_readings
  WHERE property_id = p_property_id AND (electric_delta < 0 OR water_delta < 0);

  SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY electric_delta)
  INTO v_e_median FROM public.meter_readings
  WHERE property_id = p_property_id AND electric_delta > 0 AND public.meter_counted_v1(meter_readings);

  SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY water_delta)
  INTO v_w_median FROM public.meter_readings
  WHERE property_id = p_property_id AND water_delta > 0 AND public.meter_counted_v1(meter_readings);

  -- METERS: spikes greater than 3x the median delta
  SELECT COUNT(*),
         COALESCE(jsonb_agg(jsonb_build_object(
           'session_id', session_id, 'recorded_at', recorded_at, 'read_at', coalesce(read_at, recorded_at),
           'electric_delta', electric_delta, 'electric_median', ROUND(v_e_median, 2),
           'water_delta', water_delta, 'water_median', ROUND(v_w_median, 2)
         ) ORDER BY recorded_at DESC), '[]'::jsonb)
  INTO v_meter_spike_cnt, v_meter_spike
  FROM public.meter_readings
  WHERE property_id = p_property_id
    AND public.meter_counted_v1(meter_readings)   -- meter guard: a first_reading / re_entry / misread / duplicate row never draws a spike
    AND (
      (v_e_median IS NOT NULL AND v_e_median > 0 AND electric_delta > v_e_median * 3) OR
      (v_w_median IS NOT NULL AND v_w_median > 0 AND water_delta   > v_w_median * 3)
    );

  -- RESERVATIONS: payout reconciliation (mirrors get_datahealth_report)
  SELECT COUNT(*) INTO v_resv_missing
  FROM public.airbnb_reservations
  WHERE property_id = p_property_id AND status <> 'cancelled'
    AND checkout_date < CURRENT_DATE AND payout_date IS NULL AND payout_amount IS NULL;

  SELECT COUNT(*) INTO v_resv_mismatch
  FROM public.airbnb_reservations
  WHERE property_id = p_property_id AND status <> 'cancelled'
    AND checkout_date < CURRENT_DATE
    AND host_payout IS NOT NULL AND payout_amount IS NOT NULL
    AND ABS(host_payout - payout_amount) > 100;

  v_issues_total := v_txn_dupe_groups + v_txn_no_cat + v_txn_no_payee
                  + v_meter_neg_count + v_meter_spike_cnt
                  + v_resv_missing + v_resv_mismatch;

  RETURN jsonb_build_object(
    'generated_at', now(),
    'issues_total', v_issues_total,
    'status', CASE
                WHEN v_issues_total = 0 THEN 'ok'
                WHEN (v_txn_dupe_groups + v_meter_neg_count + v_resv_mismatch) > 0 THEN 'critical'
                ELSE 'warn'
              END,
    'transactions', jsonb_build_object(
      'duplicate_groups', v_txn_dupe_groups,
      'duplicate_detail', v_txn_dupe_rows,
      'missing_category', v_txn_no_cat,
      'missing_payee', v_txn_no_payee
    ),
    'meters', jsonb_build_object(
      'negative_delta_count', v_meter_neg_count,
      'negative_detail', v_meter_negative,
      'spike_count', v_meter_spike_cnt,
      'spike_detail', v_meter_spike,
      'electric_median', ROUND(COALESCE(v_e_median, 0), 2),
      'water_median', ROUND(COALESCE(v_w_median, 0), 2)
    ),
    'reservations', jsonb_build_object(
      'payout_missing', v_resv_missing,
      'mismatch_over_100', v_resv_mismatch
    )
  );
END;
$fn$;
revoke all on function public.get_data_integrity_report(uuid) from public, anon, authenticated, service_role;
grant execute on function public.get_data_integrity_report(uuid) to public, anon, authenticated, service_role;   -- live ACL restated as found (invoker function: table RLS still applies)

CREATE OR REPLACE FUNCTION public.apply_verifier_run_v1(p_scope text, p_found jsonb, p_now timestamp with time zone DEFAULT now())
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $fn$
declare
  v_checks text[];
  v_new      jsonb := '[]'::jsonb;
  v_remind   jsonb := '[]'::jsonb;
  v_resolved jsonb := '[]'::jsonb;
  r record;
begin
  if p_scope not in ('hourly', 'daily') then
    raise exception 'scope must be hourly or daily' using errcode = '22023';
  end if;
  if p_found is null or jsonb_typeof(p_found) <> 'array' then
    raise exception 'p_found must be a json array' using errcode = '22023';
  end if;

  v_checks := case p_scope
    -- V13 (model budget) is raised by the system-verifier Edge Function in both scopes (D-227).
    -- V14-V18 (API governor, D-294) are raised by the Edge Function in the daily scope; V14-V15 hourly too (urgent).
    -- V8 (receipt reused on two live bookings, s78) runs in both scopes, so a finding that is gone resolves either way.
    -- V19 (month KPIs against the raw books, s91) is raised by run_system_verifier_v1 in the daily scope only.
    -- s143b / meter guard (D-461): V24 (meter guard findings, meter_guard_findings_v1) is raised by the system-verifier Edge Function in the daily scope only, so it resolves in the daily scope only.
    -- s115: V20 (pay records vs calendar and reports) and V22 (paid API credit gone) are raised by run_system_verifier_v1 in both scopes, V21 (calendar vs reservations) in the daily scope.
    when 'hourly' then array['V1','V2','V3','V4','V5','V7','V7b','V8','V11','V12','V13','V14','V15','V20','V22','V23']
    else                array['V1','V2','V3','V4','V5','V6','V7','V7b','V8','V10','V11','V12','V13','V14','V15','V16','V17','V18','V19','V20','V21','V22','V23','V24']
  end;

  -- Everything seen in this run: insert it, or mark it seen again. A finding
  -- that has been acknowledged stays acknowledged unless its shape changed,
  -- which is what the design's detail->>'n' comparison is for; here the whole
  -- detail is compared, because these checks carry ids rather than a count.
  for r in select value as v from jsonb_array_elements(p_found) loop
    -- An ALREADY-ACCEPTED finding is born acknowledged and never alerts. Only
    -- V10 sets detail.accepted, and only for K16's ledger_duplicates n=2. The
    -- on-conflict branch below still flips it back to open the moment the
    -- detail changes, which is what makes this safe: accepting a shape is not
    -- accepting the check forever.
    insert into public.verifier_findings as f
      (key, check_id, severity, title, detail, status, first_seen, last_seen)
    values (r.v->>'key', r.v->>'check_id', r.v->>'severity', r.v->>'title',
            coalesce(r.v->'detail', '{}'::jsonb),
            case when coalesce(r.v->'detail'->>'accepted', '') = 'true'
                 then 'acknowledged' else 'open' end,
            p_now, p_now)
    on conflict (key) do update
      set last_seen = p_now,
          severity  = excluded.severity,
          title     = excluded.title,
          detail    = excluded.detail,
          status    = case
                        when f.status = 'resolved' then 'open'
                        when f.status = 'acknowledged' and f.detail <> excluded.detail then 'open'
                        else f.status
                      end,
          resolved_at = null,
          resolved_by = null;
  end loop;

  -- s115: an acknowledged RED finding that is still being seen re-opens after 3 days, so one old "Mark handled" cannot hide an outage for good (the alert step then re-announces it).
  -- The alert step below then sends it again (red repeats after 24 hours). Yellow stays acknowledged; an accepted finding (acknowledged_at null) is untouched.
  update public.verifier_findings f set status = 'open'
   where f.status = 'acknowledged' and f.severity = 'red' and f.last_seen = p_now and f.acknowledged_at < p_now - interval '3 days';

  -- Auto-resolution 1: a ghost hold whose inquiry is already expired or
  -- cancelled. This writes exactly what expire_booking_holds_v1 writes, on
  -- exactly the rows it would have written to, and nothing else.
  for r in
    select f.key, (f.detail->>'event')::uuid as event_id
      from public.verifier_findings f
     where f.check_id = 'V3' and f.status = 'open'
       and f.last_seen = p_now
       and (f.detail->>'auto_safe')::boolean is true
  loop
    update public.calendar_events set status = 'cancelled'
     where id = r.event_id and status = 'blocked';
    if found then
      update public.verifier_findings
         set status = 'resolved', resolved_at = p_now, resolved_by = 'auto',
             detail = detail || jsonb_build_object('auto', 'The booking behind this hold had already expired, so the hold was cancelled the same way the hold releaser would have.')
       where key = r.key;
      v_resolved := v_resolved || jsonb_build_array(jsonb_build_object('key', r.key, 'title', 'Calendar hold with no live booking behind it', 'auto', true));
    end if;
  end loop;

  -- Auto-resolution 2: a stuck Messenger flow whose booking is already dead.
  -- The thread carries no booking id, so the match is the guest's e-mail AND
  -- both dates, and all three must be present. No match means no change: the
  -- safe direction is always to leave the flow alone and tell a person.
  for r in
    select f.key, f.detail->>'psid' as psid
      from public.verifier_findings f
     where f.check_id = 'V4' and f.status = 'open'
       and f.last_seen = p_now
       and coalesce(f.detail->>'email', '') <> ''
       and coalesce(f.detail->>'from', '')  <> ''
       and coalesce(f.detail->>'to', '')    <> ''
       and exists (
         select 1 from public.booking_inquiries b
          where lower(b.guest_email) = lower(f.detail->>'email')
            and b.checkin_date  = (f.detail->>'from')::date
            and b.checkout_date = (f.detail->>'to')::date
            and b.status in ('expired', 'cancelled'))
  loop
    update public.concierge_threads
       set booking_flow = booking_flow || jsonb_build_object('step', 'cancelled', 'updated_at', p_now)
     where psid = r.psid;
    if found then
      update public.verifier_findings
         set status = 'resolved', resolved_at = p_now, resolved_by = 'auto',
             detail = detail || jsonb_build_object('auto', 'The booking this conversation was waiting on had already expired, so the flow was closed and the guest can start again.')
       where key = r.key;
      v_resolved := v_resolved || jsonb_build_array(jsonb_build_object('key', r.key, 'title', 'Messenger booking stuck at the payment step', 'auto', true));
    end if;
  end loop;

  -- Auto-resolution 3 (D-235): the Airbnb calendar is the primary record. A confirmed reservation
  -- whose dates disagree with its confirmed calendar row takes the calendar's dates (nights is generated
  -- from them). Money is never touched: the payout e-mail reconciles it, and payout_totals_agree judges it.
  for r in
    select f.key, (f.detail->>'reservation')::uuid as res_id,
           (f.detail->>'calendar_from')::date as cal_from, (f.detail->>'calendar_to')::date as cal_to,
           (f.detail->>'email_from')::date as em_from, (f.detail->>'email_to')::date as em_to
      from public.verifier_findings f
     where f.check_id = 'V7' and f.status = 'open'
       and f.last_seen = p_now
       and (f.detail->>'auto_safe')::boolean is true
  loop
    update public.airbnb_reservations
       set checkin_date = r.cal_from, checkout_date = r.cal_to
     where id = r.res_id and status = 'confirmed';
    if found then
      update public.verifier_findings
         set status = 'resolved', resolved_at = p_now, resolved_by = 'auto',
             detail = detail || jsonb_build_object('auto', format(
               'The Airbnb calendar is the primary record, so the reservation dates were corrected from it: %s to %s became %s to %s.',
               coalesce(to_char(r.em_from, 'Mon FMDD'), 'no date'), coalesce(to_char(r.em_to, 'Mon FMDD'), 'no date'),
               to_char(r.cal_from, 'Mon FMDD'), to_char(r.cal_to, 'Mon FMDD')))
       where key = r.key;
      v_resolved := v_resolved || jsonb_build_array(jsonb_build_object('key', r.key, 'title', 'Reservation dates corrected from the Airbnb calendar', 'auto', true));
    end if;
  end loop;

  -- V7b is a weekly line plus ONE Follow-ups task per stay (D-218); the task closes itself below.
  for r in
    select f.detail->>'uid' as uid, f.detail->>'code' as code, f.detail->>'from' as d_from, f.detail->>'to' as d_to
      from public.verifier_findings f
     where f.check_id = 'V7b' and f.status = 'open' and f.last_seen = p_now
  loop
    perform public.system_task_open_v1(
      (select ce.property_id from public.calendar_events ce where ce.uid = r.uid limit 1),
      'airbnb_unmatched', r.uid,
      'Find the booking e-mail for Airbnb ' || coalesce(r.code, 'stay') || ' (' || r.d_from || ' to ' || r.d_to || ')',
      'The Airbnb calendar shows this stay but no booking e-mail matched it in 24 hours. Check the cascadereservations inbox, or the reservation on Airbnb.',
      'normal');
  end loop;

  -- Gone: open findings of a check this scope ran, that this run did not see.
  for r in
    update public.verifier_findings f
       set status = 'resolved', resolved_at = p_now, resolved_by = 'auto'
     where f.status in ('open', 'acknowledged')
       and f.check_id = any (v_checks)
       and f.last_seen < p_now
    returning f.key, f.title, f.severity
  loop
    v_resolved := v_resolved || jsonb_build_array(jsonb_build_object('key', r.key, 'title', r.title, 'auto', false));
  end loop;

  perform public.system_task_close_missing_v1('airbnb_unmatched',
    array(select f.detail->>'uid' from public.verifier_findings f where f.check_id = 'V7b' and f.status in ('open', 'acknowledged')),
    null, 'Closed automatically: the booking e-mail arrived and the stay is linked.');

  -- s117: system tasks whose subject is decided, restocked or stale close themselves (hourly). A sweep problem must never block the verifier run.
  begin
    perform public.system_tasks_expire_v1(p_now);
  exception when others then
    raise warning 's117 system_tasks_expire_v1: % (%)', sqlerrm, sqlstate;
  end;

  -- Worth saying out loud: never alerted, or alerted long enough ago to be
  -- worth repeating. Acknowledged findings are never reminded about; that is
  -- the whole point of the button.
  for r in
    update public.verifier_findings f
       set last_alerted_at = p_now
     where f.status = 'open'
       and f.last_seen = p_now
       and (f.last_alerted_at is null
            or f.last_alerted_at < p_now - (case when f.severity = 'red' then interval '24 hours' else interval '7 days' end))
    returning f.key, f.check_id, f.severity, f.title, f.detail, f.first_seen
  loop
    if r.first_seen = p_now then
      v_new := v_new || jsonb_build_array(jsonb_build_object('key', r.key, 'check_id', r.check_id, 'severity', r.severity, 'title', r.title, 'detail', r.detail));
    else
      v_remind := v_remind || jsonb_build_array(jsonb_build_object('key', r.key, 'check_id', r.check_id, 'severity', r.severity, 'title', r.title, 'detail', r.detail));
    end if;
  end loop;

  return jsonb_build_object('new', v_new, 'remind', v_remind, 'resolved', v_resolved);
end;
$fn$;
revoke all on function public.apply_verifier_run_v1(text, jsonb, timestamptz) from public, anon, authenticated, service_role;
grant execute on function public.apply_verifier_run_v1(text, jsonb, timestamptz) to service_role;   -- live: postgres + service_role

-- 6. the nightly findings, called by system-verifier (V24) -----------------------------------------------------------------------------------------------------------------------------------
create or replace function public.meter_guard_findings_v1(p_property_id uuid default null, p_now timestamptz default now())
returns table (reading_id uuid, kind text, severity text, details jsonb)
language sql
stable
security definer
set search_path to ''
as $fn$
with
base as (
  select m.id, m.session_id, m.property_id, m.recorded_at, m.meter_flag, m.electric_prev, m.electric_curr, m.electric_delta, m.water_prev, m.water_curr, m.water_delta,
         cs.checkout_date, cs.nights_stayed, (m.recorded_at at time zone 'Asia/Manila')::date rec_day,
         m.read_at, m.read_at_source, m.meter_notes,
         (coalesce(m.read_at, m.recorded_at) at time zone 'Asia/Manila')::date read_day,
         coalesce(cs.checkout_date, (coalesce(m.read_at, m.recorded_at) at time zone 'Asia/Manila')::date) cd,
         public.meter_counted_v1(m) counted
    from public.meter_readings m left join public.cleaning_sessions cs on cs.id = m.session_id
   where (p_property_id is null or m.property_id = p_property_id)
),
elig as (
  select b.id, b.session_id, b.property_id, b.recorded_at, b.cd, b.meter_flag, b.electric_prev, b.water_prev, b.electric_delta, b.water_delta,
         coalesce(b.electric_curr, b.electric_prev + b.electric_delta) ec,
         coalesce(b.water_curr, b.water_prev + b.water_delta) wc,
         lag(coalesce(b.electric_curr, b.electric_prev + b.electric_delta)) over w pe,
         lag(coalesce(b.water_curr, b.water_prev + b.water_delta)) over w pw,
         lag(b.cd) over w pcd
    from base b
   where b.counted and b.electric_prev > 0 and b.water_prev > 0 and b.electric_delta >= 0 and b.water_delta >= 0
  window w as (partition by b.property_id order by b.electric_prev, coalesce(b.electric_curr, b.electric_prev + b.electric_delta), b.cd, b.recorded_at, b.id)
),
med as (
  select e.property_id, count(*) n,
         percentile_cont(0.5) within group (order by e.electric_delta / greatest(1, e.cd - e.pcd)) filter (where e.electric_delta > 0) ke,
         percentile_cont(0.5) within group (order by e.water_delta / greatest(1, e.cd - e.pcd)) filter (where e.water_delta > 0) kw
    from elig e
   where e.pcd is not null and e.recorded_at >= p_now - interval '60 days'
   group by e.property_id
),
late as (
  select b.*, (b.rec_day - coalesce(b.checkout_date, b.read_day)) nd
    from base b
   where b.meter_flag is null and b.recorded_at >= p_now - interval '30 days'
)
select e.id as reading_id, 'meter_chain_broken'::text as kind, 'red'::text as severity,
       jsonb_build_object('session_id', e.session_id, 'checkout', e.cd, 'reading', e.ec, 'prev', e.electric_prev, 'before', e.pe,
                          'water_prev', e.water_prev, 'water_before', e.pw,
                          'meter', case when abs(e.electric_prev - e.pe) > 0.5 and abs(e.water_prev - e.pw) > 0.01 then 'both'
                                        when abs(e.electric_prev - e.pe) > 0.5 then 'electric' else 'water' end) as details
  from elig e
 where e.meter_flag is null and e.pe is not null and (abs(e.electric_prev - e.pe) > 0.5 or abs(e.water_prev - e.pw) > 0.01)
union all
select b.id, 'meter_photo_date', 'yellow',
       jsonb_build_object('session_id', b.session_id, 'checkout', b.checkout_date, 'taken', b.read_day, 'source', b.read_at_source)
  from base b
 where b.meter_flag is null and b.recorded_at >= p_now - interval '30 days'
   and ((b.checkout_date is not null and b.read_at_source in ('photo_exif', 'photo_file') and (b.read_day < b.checkout_date - 1 or b.read_day > b.checkout_date + 3))
        or 'photo_time_off' = any (b.meter_notes))
union all
select b.id, 'meter_same_number', 'yellow',
       jsonb_strip_nulls(jsonb_build_object('session_id', b.session_id, 'checkout', b.cd,
         'meter', case when b.electric_delta = 0 and b.water_delta = 0 then 'both' when b.electric_delta = 0 then 'electric' when b.water_delta = 0 then 'water' end,
         'n', case when b.electric_delta <> 0 and b.water_delta = 0 then coalesce(b.water_curr, b.water_prev) else coalesce(b.electric_curr, b.electric_prev) end))
  from base b
 where b.meter_flag is null and b.recorded_at >= p_now - interval '30 days'
   and ((b.electric_delta = 0 and coalesce(b.nights_stayed, 0) > 0) or 'same_as_last' = any (b.meter_notes))
union all
select l.id, 'meter_late_entry', 'yellow',
       jsonb_build_object('session_id', l.session_id, 'checkout', l.cd, 'days', l.nd)
  from late l
 where l.nd > 3 or 'late_entry' = any (l.meter_notes)
union all
select e.id, 'meter_spike', 'yellow',
       jsonb_build_object('session_id', e.session_id, 'checkout', e.cd, 'days', greatest(1, e.cd - e.pcd),
                          'kwh_per_day', round(e.electric_delta / greatest(1, e.cd - e.pcd), 2),
                          'm3_per_day', round(e.water_delta / greatest(1, e.cd - e.pcd), 3))   -- no moving medians here: they change nightly and would reopen an acknowledged finding
  from elig e join med md on md.property_id = e.property_id
 where e.meter_flag is null and e.pcd is not null and e.recorded_at >= p_now - interval '60 days' and md.n >= 3
   and ((md.ke > 0 and e.electric_delta / greatest(1, e.cd - e.pcd) > 3 * md.ke) or (md.kw > 0 and e.water_delta / greatest(1, e.cd - e.pcd) > 3 * md.kw))
$fn$;
revoke all on function public.meter_guard_findings_v1(uuid, timestamptz) from public, anon, authenticated, service_role;
grant execute on function public.meter_guard_findings_v1(uuid, timestamptz) to service_role;

-- 7. read-back: the release must have landed as written (a failure rolls everything back) ----------------------------------------------------------------------------------------------------
do $$
begin
  if exists (select 1 from public.meter_readings where read_at is null or read_at_source is null) then raise exception 'meter guard: a reading was left without read_at' using errcode = '55000'; end if;
  if has_function_privilege('anon', 'public.meter_guard_findings_v1(uuid,timestamptz)', 'execute') or has_function_privilege('authenticated', 'public.meter_guard_findings_v1(uuid,timestamptz)', 'execute')
     or not has_function_privilege('service_role', 'public.meter_guard_findings_v1(uuid,timestamptz)', 'execute') then raise exception 'meter guard: findings function grants are wrong' using errcode = '55000'; end if;
  if not has_function_privilege('anon', 'public.meter_counted_v1(public.meter_readings)', 'execute') or not has_function_privilege('authenticated', 'public.meter_counted_v1(public.meter_readings)', 'execute')
     or not has_function_privilege('service_role', 'public.meter_counted_v1(public.meter_readings)', 'execute') then raise exception 'meter guard: the report cannot call the counted rule' using errcode = '55000'; end if;
  if has_function_privilege('anon', 'public.meter_chain_v1(uuid)', 'execute') or has_function_privilege('authenticated', 'public.meter_chain_v1(uuid)', 'execute') then raise exception 'meter guard: an API role can run meter_chain_v1' using errcode = '55000'; end if;
  if has_function_privilege('anon', 'public.apply_verifier_run_v1(text,jsonb,timestamptz)', 'execute') or has_function_privilege('authenticated', 'public.apply_verifier_run_v1(text,jsonb,timestamptz)', 'execute') then raise exception 'meter guard: an API role can run apply_verifier_run_v1' using errcode = '55000'; end if;
  perform 1 from public.meter_guard_findings_v1();   -- the rules parse and run on the live rows
end $$;

