-- figures_check_20270203: the figures that came out wrong when every figure in the apps was worked out again from the records (owner, 24 Dec 2026: "verify that all kpis and calculations are correct").
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction. Nine read functions change; no table, row, policy, grant or signature changes.
--
--   utility_cycle_php_v1        a cycle whose last reading is before its end is estimated to its end (was: only the days with a reading, so the bill opened too low)
--   utility_last_bill_v1        between the reading day and the day the bill row opens, the ended cycle is the last bill (was: shown nowhere for those days)
--   kpi_tab_v1                  the target's monthly costs leave out the one-time 'unaccounted' catch-up entry (was: a third of it in every month's costs for three months)
--   hospitality_metrics_core_v1 cancellation rate without direct requests that never were bookings; returning guests also when they came back inside the period; future nights with the stay under way
--   admin_stays_v1, kpi_recompute_v1  a stay changed after booking counts what its payout came to (was: the first price)
--   get_admin_overview_v1, admin_review_queue_v1  'to review' without the estimates of coming Airbnb payouts, which no person reviews
--   staff_pay_my_requests_v1    + months {"YYYY-MM": pesos}: a request's amount by the month the work was done (an app that does not know the key ignores it)
-- Guard (55000, nothing changes): every function must be the known live body or this release's.
-- Rollback: supabase/rollbacks/20270203_figures_check.sql

do $patch$
declare r record; v_def text; v_md5 text; v_e integer;
begin
  -- one row a function: its known body, its body after, and the edits in order (anchor, new text)
  for r in select * from (values
    ('public.utility_cycle_php_v1(uuid, text, date, date, jsonb)', 'd06867f822981f62c9aec6c9777c71ba', 'ede7d9531a2d70b51f8d869edddf912f', array[
[$a$    if v_last is null then return null; end if;
    select r.php_per_kwh into v_rate$a$,
$b$    if v_last is null then return null; end if;
    if v_last < p_to then v_use := v_use / (v_last - p_from) * (p_to - p_from); end if; -- figures check: the days after the last reading run at the average so far, the way utility_bill_estimate_v1 forecasts
    select r.php_per_kwh into v_rate$b$],
[$a$    if v_last is null then return null; end if;
    return public.utility_water_php_v1$a$,
$b$    if v_last is null then return null; end if;
    if v_last < p_to then v_use := v_use / (v_last - p_from) * (p_to - p_from); end if;
    return public.utility_water_php_v1$b$]]),
    ('public.utility_last_bill_v1(uuid, text)', 'a173c6acbf0303ed9044e3976199cc30', '86aa86ce5d88894e06eececaaeebe4a0', array[
[$a$AS $function$
  select jsonb_build_object($a$,
$b$AS $function$
  -- figures check: a cycle that has ended but whose bill row opens only on the remind day is shown as the last bill (id null, status 'due', dates assumed), so the days in between are never blank
  with e as (
    select r.period, r.row_from, r.row_to
      from public.utility_meter_cycle_v1(p_property_id, p_kind, public.manila_today(), public.utility_billing_cfg_v1()) c
      cross join lateral public.utility_meter_rows_v1(p_property_id, p_kind, to_char(c.cycle_from, 'YYYY-MM')) r
     where c.from_assumed and r.id is null and r.period = to_char(c.cycle_from, 'YYYY-MM') and r.row_to = c.cycle_from
       and exists (select 1 from public.utility_bills b where b.property_id = p_property_id and b.kind = p_kind)
       and not exists (select 1 from public.utility_bills b where b.property_id = p_property_id and b.kind = p_kind and b.period >= to_char(c.cycle_from, 'YYYY-MM'))
  )
  select jsonb_build_object(
           'id', null, 'period', e.period, 'from', e.row_from, 'to', e.row_to, 'to_assumed', true,
           'usage', (select round(case p_kind when 'electric' then coalesce(sum(u.kwh), 0) else coalesce(sum(u.m3), 0) end, 2) from public.utility_daily_use_v1(p_property_id, e.row_from + 1, e.row_to) u),
           'estimate_php', public.utility_cycle_php_v1(p_property_id, p_kind, e.row_from, e.row_to, public.utility_billing_cfg_v1()), 'paid_php', null, 'paid_on', null,
           'paid_by_name', null, 'status', 'due', 'has_proof', false)
    from e where p_kind in ('electric', 'water')
  union all
  (select jsonb_build_object($b$],
[$a$   where b.property_id = p_property_id and b.kind = p_kind and p_kind in ('electric', 'water')
   order by b.period desc limit 1;$a$,
$b$   where b.property_id = p_property_id and b.kind = p_kind and p_kind in ('electric', 'water') and not exists (select 1 from e)
   order by b.period desc limit 1);$b$]]),
    ('public.kpi_tab_v1(uuid, date)', '2b5afa8c7aa19051af68f100c380e5b7', '658138fca3281161a3b74dc42ed5bc1a', array[
[$a$      from (select (public.get_finance_summary((v_m0 - (k * interval '1 month'))::date, p_property_id) ->> 'expenses')::numeric e from generate_series(1, 3) k) x$a$,
$b$      from (select (public.get_finance_summary((v_m0 - (k * interval '1 month'))::date, p_property_id) ->> 'expenses')::numeric
                   - (select coalesce(sum(t.gross_amount), 0) from public.transactions t -- figures check: the one-time catch-up entry is not a monthly cost
                       where t.property_id = p_property_id and t.txn_type = 'expense' and t.status = 'confirmed' and t.category = 'unaccounted'
                         and t.transaction_date >= (v_m0 - (k * interval '1 month'))::date and t.transaction_date < (v_m0 - ((k - 1) * interval '1 month'))::date) e
              from generate_series(1, 3) k) x$b$]]),
    ('public.hospitality_metrics_core_v1(uuid, date, date, boolean)', '0ef09772e45788cfc56b5229f132f123', '5e0c592f6d4db0d4799459c7659cb619', array[
[$a$  select count(*) filter (where exists (select 1 from public.admin_stays_v1(p_property_id) p where p.guest_id = done.guest_id and p.status in ('confirmed','completed') and p.checkout < p_start)),$a$,
$b$  -- figures check: "returning" = an earlier stay before this guest's latest one in the period, so a long period also sees the guests who came back inside it
  select count(*) filter (where exists (select 1 from public.admin_stays_v1(p_property_id) p where p.guest_id = done.guest_id and p.status in ('confirmed','completed') and p.checkout < done.last_out)),$b$],
[$a$    select distinct guest_id from public.admin_stays_v1(p_property_id) s
    where s.guest_id is not null and s.status in ('confirmed','completed') and s.checkout >= p_start and s.checkout < p_end_exclusive and s.checkout <= v_today$a$,
$b$    select guest_id, max(s.checkout) last_out from public.admin_stays_v1(p_property_id) s
    where s.guest_id is not null and s.status in ('confirmed','completed') and s.checkout >= p_start and s.checkout < p_end_exclusive and s.checkout <= v_today group by guest_id$b$],
[$a$  from public.admin_stays_v1(p_property_id) s where s.checkin >= p_start and s.checkin < p_end_exclusive;

  -- Future booked nights$a$,
$b$  from public.admin_stays_v1(p_property_id) s where s.checkin >= p_start and s.checkin < p_end_exclusive
    -- figures check: a direct request that was declined or cancelled before any money came in was never a booking
    and not (s.stay_kind = 'direct' and s.status = 'cancelled' and not exists (select 1 from public.booking_payments bp where bp.booking_id = s.stay_id));

  -- Future booked nights$b$],
[$a$s where s.status = 'confirmed' and s.checkout > v_today;$a$,
$b$s where s.status in ('confirmed','completed') and s.checkout > v_today; -- figures check: a stay turns completed when its payout lands, while the guest is still in$b$]]),
    ('public.admin_stays_v1(uuid)', '01949bf69b2954c2f62620dd1cd5308c', '7bba4869be59da8e8c2d9d028e6ca509', array[
[$a$           when r.host_payout is not null then round(r.host_payout + coalesce(r.host_service_fee, 0), 2)$a$,
$b$           -- figures check: a finished stay that was made longer or shorter after booking keeps its first price in host_payout; the payout received says what it came to (long stays are paid in parts, so they are left alone)
           when r.host_payout > 0 and r.payout_amount > 0 and abs(r.payout_amount - r.host_payout) >= 1 and r.status = 'completed' and r.checkout_date - r.checkin_date < 28 and r.checkout_date <= public.manila_today()
             then round(r.payout_amount * (r.host_payout + coalesce(r.host_service_fee, 0)) / r.host_payout, 2)
           when r.host_payout is not null then round(r.host_payout + coalesce(r.host_service_fee, 0), 2)$b$]]),
    ('public.kpi_recompute_v1(uuid, date, date)', '2b827f194882d48f947af5f83a6d52cc', '5ea306b1ed64860d9cd5941789782341', array[
[$a$                    round(r.host_payout + coalesce(r.host_service_fee, 0), 2)) rev$a$,
$b$                    case when r.host_payout > 0 and r.payout_amount > 0 and abs(r.payout_amount - r.host_payout) >= 1 and r.status = 'completed' and r.checkout_date - r.checkin_date < 28 and r.checkout_date <= public.manila_today()
                         then round(r.payout_amount * (r.host_payout + coalesce(r.host_service_fee, 0)) / r.host_payout, 2) end,
                    round(r.host_payout + coalesce(r.host_service_fee, 0), 2)) rev$b$]]),
    ('public.get_admin_overview_v1(uuid)', '75e6d785ecd2ea63df87433d34bfe1dd', '4347e6a7266fe98e00cee09db9cb1754', array[
[$a$      'pendingReviewCount', (select count(*) from public.transactions t where t.property_id = p_property_id and t.status = 'pending_review'),$a$,
$b$      -- figures check: the same rows the review queue lists; the estimate of a coming Airbnb payout waits for its payout, not for a person; one still open two days after check-in is listed
      'pendingReviewCount', (select count(*) from public.transactions t where t.property_id = p_property_id and t.status = 'pending_review' and not (t.source in ('airbnb', 'airbnb_email') and t.transaction_date > public.manila_today() - 2) and not (t.source = 'direct_booking' and t.booking_id is not null)),$b$],
[$a$from public.transactions t where t.property_id = p_property_id and t.status = 'pending_review'),
      'paymentReviewCount'$a$,
$b$from public.transactions t where t.property_id = p_property_id and t.status = 'pending_review' and not (t.source in ('airbnb', 'airbnb_email') and t.transaction_date > public.manila_today() - 2) and not (t.source = 'direct_booking' and t.booking_id is not null)),
      'paymentReviewCount'$b$]]),
    ('public.admin_review_queue_v1(uuid)', '48ef55da008a00763a0ec2d9fc9053dc', 'ede8e9e506d0f53511464a848847ce80', array[
[$a$into v_count, v_total
    from public.transactions t
   where t.property_id = p_property_id and t.status = 'pending_review' and not (t.source = 'direct_booking' and t.booking_id is not null)$a$,
$b$into v_count, v_total
    from public.transactions t -- figures check: without the estimates of coming Airbnb payouts, which their payout e-mails settle; one still open two days after check-in is listed
   where t.property_id = p_property_id and t.status = 'pending_review' and not (t.source in ('airbnb', 'airbnb_email') and t.transaction_date > public.manila_today() - 2) and not (t.source = 'direct_booking' and t.booking_id is not null)$b$],
[$a$      from public.transactions t
     where t.property_id = p_property_id and t.status = 'pending_review' and not (t.source = 'direct_booking' and t.booking_id is not null)$a$,
$b$      from public.transactions t
     where t.property_id = p_property_id and t.status = 'pending_review' and not (t.source in ('airbnb', 'airbnb_email') and t.transaction_date > public.manila_today() - 2) and not (t.source = 'direct_booking' and t.booking_id is not null)$b$]]),
    ('public.staff_pay_my_requests_v1()', 'a966f5149b50bee604b2a5851a256259', '824c99d7748b570a6a33d68d07991541', array[
[$a$      'date_to', (select max((l ->> 'date')::date) from jsonb_array_elements(q.lines) l),
$a$,
$b$      'date_to', (select max((l ->> 'date')::date) from jsonb_array_elements(q.lines) l),
      -- figures check: the pesos of this request by the month the work was done, so "earned in December" is December's work, whenever it was asked for or paid
      'months', (select jsonb_object_agg(x.m, x.amt) from (select left(l ->> 'date', 7) m, sum((l ->> 'amount')::numeric) amt from jsonb_array_elements(q.lines) l where l ->> 'date' is not null group by 1) x),
$b$]])
  ) as t(fn, md5_from, md5_to, edits) loop
    select md5(replace(p.prosrc, chr(13), '')), replace(pg_get_functiondef(p.oid), chr(13), '') into v_md5, v_def from pg_proc p where p.oid = to_regprocedure(r.fn);
    continue when v_md5 = r.md5_to; -- already done
    if v_md5 is distinct from r.md5_from then
      raise exception 'figures check: % is not a known body (md5 %): re-cut it from the live body', r.fn, coalesce(v_md5, 'missing') using errcode = '55000';
    end if;
    for v_e in 1 .. array_length(r.edits, 1) loop
      if (length(v_def) - length(replace(v_def, r.edits[v_e][1], ''))) <> length(r.edits[v_e][1]) then
        raise exception 'figures check: anchor % is not in % exactly once', v_e, r.fn using errcode = '55000';
      end if;
      v_def := replace(v_def, r.edits[v_e][1], r.edits[v_e][2]);
    end loop;
    execute v_def;
    select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.oid = to_regprocedure(r.fn);
    if v_md5 is distinct from r.md5_to then
      raise exception 'figures check: % did not come out as reviewed (md5 %)', r.fn, v_md5 using errcode = '55000';
    end if;
  end loop;
end $patch$;
