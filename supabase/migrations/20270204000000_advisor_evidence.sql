-- advisor_evidence_20270204: what the price Advisor works from (owner, 24 Dec 2026: "how would the advisor sound advise if it does not any solid reference or data to base on").
-- It only adds, except that price_advisor_inputs_v1 is replaced (same signature, same keys) with its known faults fixed. The Pricing part two release carries this file in its own release.
--
--   advisor_stays_v1            internal: every stay once, as slept. Airbnb and direct; a direct stay's mirror row counts as direct; a stay cancelled after check-in keeps the nights slept.
--   price_advisor_inputs_v1     uses it. Expenses: confirmed only, without the rows Airbnb itself deducted (they are in the payout already).
--   airbnb_month_reports        Airbnb's own monthly totals, one row a month, loaded privately from the owner's earnings reports. NO FIGURE OF THE OWNER IS IN THIS FILE: the repository is public.
--   price_advisor_settings      the figures someone typed for the Advisor (what to keep, fixed costs, supplies), shared by every phone. Limits and price rules live in pricing_settings (20270205), which Automatic reads.
--   advisor_costs_v1            internal: what a stay costs, one figure for the Advisor and the loss warnings.
--   price_advisor_evidence_v1   read_finance: the stays (no names, no codes), closed nights, what a stay costs, Airbnb's months beside the app's payouts, and the server's own totals for the app to check its sums against.
--   price_advisor_settings_save_v1  whoever may publish rates.
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
-- Rollback: supabase/rollbacks/20270204_advisor_evidence.sql

-- Guard (55000, nothing changes): price_advisor_inputs_v1 must be the known live body or this release's.
do $guard$
declare v_md5 text;
begin
  select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.oid = to_regprocedure('public.price_advisor_inputs_v1(uuid,date,date)');
  if v_md5 is null or v_md5 not in ('d37cc091e44d46aae28dcc4da1d1c077', '6e033955119cc7bc1b814019ab62551c') then
    raise exception 'advisor evidence: price_advisor_inputs_v1 is not a known body (md5 %): re-cut it from the live body', coalesce(v_md5, 'missing') using errcode = '55000';
  end if;
end $guard$;

create table if not exists public.airbnb_month_reports (
  property_id uuid not null references public.properties(id),
  month       date not null check (month = date_trunc('month', month)::date),
  gross       numeric(12,2) not null check (gross >= 0),
  taken_back  numeric(12,2) not null default 0 check (taken_back >= 0),
  fee         numeric(12,2) not null check (fee >= 0),
  tax         numeric(12,2) not null default 0 check (tax >= 0),
  paid        numeric(12,2) not null,
  nights      integer not null check (nights >= 0),
  loaded_at   timestamptz not null default now(),
  primary key (property_id, month),
  constraint airbnb_month_reports_adds_up check (gross - taken_back - fee - tax = paid) -- a mistyped figure is refused
);
create table if not exists public.price_advisor_settings (
  property_id uuid primary key references public.properties(id),
  settings    jsonb not null check (jsonb_typeof(settings) = 'object' and pg_column_size(settings) < 8192),
  review      jsonb not null default '{}', -- the answers to the monthly review (pricing_review_v1, 20270205); never overwritten by a phone that saves its figures
  updated_at  timestamptz not null default now(),
  updated_by  uuid
);
alter table public.airbnb_month_reports enable row level security;
alter table public.price_advisor_settings enable row level security;
revoke all on public.airbnb_month_reports, public.price_advisor_settings from public, anon, authenticated, service_role;

create or replace function public.advisor_stays_v1(p_property_id uuid)
returns table(ci date, co date, ch text, booked date, paid numeric, cut boolean)
language sql stable set search_path = '' as $$
  select r.checkin_date, r.checkout_date, 'airbnb',
         coalesce((select min(t.booking_date) from public.airbnb_transactions t where t.property_id = r.property_id and t.row_type = 'reservation' and t.confirmation_code = r.confirmation_code),
                  (r.created_at at time zone 'Asia/Manila')::date),
         -- a finished stay is worth what was paid for it; long stays are paid in parts, so they keep the booked payout
         case when r.status = 'completed' and r.payout_amount > 0 and r.checkout_date - r.checkin_date < 28 then r.payout_amount else r.host_payout end, false
    from public.airbnb_reservations r
   where r.property_id = p_property_id and r.source = 'airbnb' and r.status in ('completed', 'confirmed') and r.checkout_date > r.checkin_date
  union all
  -- cancelled after check-in: the nights slept count as sold, and what was paid says nothing about a price
  select r.checkin_date, least(r.checkout_date, (r.cancelled_at at time zone 'Asia/Manila')::date), 'airbnb', (r.created_at at time zone 'Asia/Manila')::date, null, true
    from public.airbnb_reservations r
   where r.property_id = p_property_id and r.source = 'airbnb' and r.status = 'cancelled' and (r.cancelled_at at time zone 'Asia/Manila')::date > r.checkin_date and r.checkout_date > r.checkin_date
  union all
  select b.checkin_date, b.checkout_date, 'direct', (b.submitted_at at time zone 'Asia/Manila')::date, b.total_amount, false
    from public.booking_inquiries b
   where b.property_id = p_property_id and b.status = 'confirmed' and b.checkout_date > b.checkin_date
$$;
revoke all on function public.advisor_stays_v1(uuid) from public, anon, authenticated, service_role;

create or replace function public.price_advisor_inputs_v1(p_property_id uuid, p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_today date := public.manila_today();
  v_from date; v_to date; v_hist date; v_start date;
  v_win_end date; v_win_start date; v_first_exp date; v_exp_months int;
  v_months jsonb; v_cats jsonb; v_fee jsonb;
begin
  perform public.admin_require('read_finance', p_property_id);
  if p_from is null or p_to is null or p_to < p_from then
    raise exception using errcode = '22023', message = 'p_from and p_to must be dates with p_to on or after p_from';
  end if;
  v_from := date_trunc('month', p_from)::date;
  v_to := date_trunc('month', p_to)::date;
  if v_to > (v_from + interval '11 months')::date then
    raise exception using errcode = '22023', message = 'at most 12 months at a time';
  end if;

  -- First night on record: nothing before it is known, so it is not capacity.
  select min(d) into v_hist from (
    select min(checkin_date) d from public.airbnb_reservations where property_id = p_property_id and status in ('completed', 'confirmed')
    union all select min(checkin_date) from public.booking_inquiries where property_id = p_property_id and status = 'confirmed'
    union all select min(checkin_date) from public.calendar_events where property_id = p_property_id and status = 'confirmed'
  ) h;
  select accounting_start into v_start from public.acct_settings where property_id = p_property_id;

  with m as (
    select g::date as ms, (g + interval '1 month')::date as me, (g - interval '1 year')::date as ls, (g - interval '1 year' + interval '1 month')::date as le
    from generate_series(v_from::timestamp, v_to::timestamp, interval '1 month') g
  ),
  src as (
    select s.ci, s.co, s.ch from public.advisor_stays_v1(p_property_id) s -- a direct stay's mirror row in airbnb_reservations is direct, and a stay cancelled after its first night keeps the nights slept
    union all select checkin_date, checkout_date, case when source = 'airbnb' then 'airbnb' else 'direct' end from public.calendar_events
      where property_id = p_property_id and status = 'confirmed'
  ),
  nights as (
    select d::date as night, bool_or(s.ch = 'airbnb') as is_airbnb
    from src s, generate_series(s.ci::timestamp, (s.co - 1)::timestamp, interval '1 day') d
    where s.co > s.ci group by 1
  ),
  held as (
    select distinct d::date as night
    from public.calendar_events e, generate_series(e.checkin_date::timestamp, (e.checkout_date - 1)::timestamp, interval '1 day') d
    where e.property_id = p_property_id and e.status = 'blocked' and e.checkout_date > e.checkin_date
      and e.block_reason in ('brownout', 'maintenance', 'owner_use') and e.block_reason_source in ('auto', 'staff')
  ),
  held_free as (select h.night from held h where not exists (select 1 from nights n where n.night = h.night)),
  pay as (
    select d::date as night, s.paid / (s.co - s.ci) as per_night -- what was really paid, once it is
    from public.advisor_stays_v1(p_property_id) s, generate_series(s.ci::timestamp, (s.co - 1)::timestamp, interval '1 day') d
    where s.ch = 'airbnb' and s.paid is not null
  ),
  cov as (select m.*, case when v_hist is null then 0 else greatest(0, least(m.le, v_today) - greatest(m.ls, v_hist)) end as covered from m)
  select coalesce(jsonb_agg(jsonb_build_object(
    'month', c.ms,
    'days', c.me - c.ms,
    'held_nights', (select count(*) from held_free f where f.night >= c.ms and f.night < c.me),
    'ly_month', c.ls,
    'ly_days_covered', c.covered,
    'ly_airbnb_nights', case when c.covered = 0 then null else (select count(*) from nights n where n.is_airbnb and n.night >= greatest(c.ls, v_hist) and n.night < least(c.le, v_today)) end,
    'ly_direct_nights', case when c.covered = 0 then null else (select count(*) from nights n where not n.is_airbnb and n.night >= greatest(c.ls, v_hist) and n.night < least(c.le, v_today)) end,
    'ly_held_nights', case when c.covered = 0 then null else (select count(*) from held_free f where f.night >= greatest(c.ls, v_hist) and f.night < least(c.le, v_today)) end,
    'ly_stays', (select count(*) from public.advisor_stays_v1(p_property_id) s where s.ci < c.le and s.co > c.ls)
              + (select count(*) from public.calendar_events e where e.property_id = p_property_id and e.status = 'confirmed' and e.source <> 'airbnb' and e.checkin_date < c.le and e.checkout_date > c.ls
                   and not exists (select 1 from public.advisor_stays_v1(p_property_id) s where s.ci = e.checkin_date and s.co = e.checkout_date)),
    'ly_payout_total', (select sum(p.per_night) from pay p where p.night >= c.ls and p.night < c.le),
    'ly_paid_nights', (select count(*) from pay p where p.night >= c.ls and p.night < c.le)
  ) order by c.ms), '[]'::jsonb) into v_months from cov c;

  v_win_end := least(v_from, date_trunc('month', v_today)::date);
  -- the last three full months, never earlier than the books: before them most costs were not written down, and a yearly average of those months is far too low. The KPI tab counts the same way.
  v_win_start := greatest((v_win_end - interval '3 months')::date, least(coalesce(date_trunc('month', v_start)::date, '-infinity'::date), (v_win_end - interval '1 month')::date));
  select min(transaction_date) into v_first_exp from public.transactions
    where property_id = p_property_id and txn_type = 'expense' and status = 'confirmed' and source <> 'airbnb' and transaction_date >= v_win_start and transaction_date < v_win_end;
  if v_first_exp is not null then
    v_exp_months := greatest(1, (extract(year from v_win_end)::int - extract(year from v_first_exp)::int) * 12 + extract(month from v_win_end)::int - extract(month from v_first_exp)::int);
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('category', category, 'total', total, 'rows', n, 'estimate_total', est, 'months', mon) order by category), '[]'::jsonb) into v_cats from (
    select t.category, sum(t.gross_amount) as total, count(*) as n, count(distinct date_trunc('month', t.transaction_date)) as mon, -- in how many of the months: a bill in one of three is probably missing in two
           coalesce(sum(t.gross_amount) filter (where v_start is null or t.transaction_date < v_start), 0) as est
    from public.transactions t
    where t.property_id = p_property_id and t.txn_type = 'expense' and t.status = 'confirmed' and t.source <> 'airbnb' and t.transaction_date >= v_win_start and t.transaction_date < v_win_end
    group by t.category
  ) x;

  -- The share of the gross Airbnb kept as its fee, over a year of stays that have both figures.
  select jsonb_build_object('rate', case when sum(r.host_payout + r.host_service_fee) > 0 then sum(r.host_service_fee) / sum(r.host_payout + r.host_service_fee) end, 'stays', count(*)) into v_fee
  from public.airbnb_reservations r
  where r.property_id = p_property_id and r.status in ('completed', 'confirmed') and r.host_payout is not null and r.host_service_fee is not null
    and r.checkin_date >= (v_win_end - interval '12 months')::date and r.checkin_date < v_win_end;

  return jsonb_build_object(
    'from', v_from, 'to', v_to, 'today', v_today, 'history_start', v_hist, 'accounting_start', v_start,
    'months', v_months,
    'expenses', jsonb_build_object('window_start', v_win_start, 'window_end', v_win_end, 'months_covered', v_exp_months, 'categories', v_cats),
    'airbnb_fee', v_fee);
end;
$$;

-- What a stay costs: cleaning and transport at today's rate, supplies from the stock list (what one booking uses at the last price), power from the meter over the last 90 days.
-- One figure for the whole app: the Advisor and every loss warning (_pricing_costs_v1) read it here.
create or replace function public.advisor_costs_v1(p_property_id uuid) returns jsonb
language plpgsql stable set search_path = '' as $$
declare v_today date := public.manila_today(); v_rate record; v_sup record; v_a date; v_b date; v_kwh numeric; v_sold integer; v_php numeric; v_own text;
begin
  select s.settings ->> 'clean' into v_own from public.price_advisor_settings s where s.property_id = p_property_id; -- cleaning and transport as the owner accepted it in the monthly review; the pay rate itself is not touched
  select c.regular_rate clean, c.transport_rate transport into v_rate from public.cleaner_rate_schedule c
   where c.property_id = p_property_id and c.effective_from <= v_today order by c.effective_from desc limit 1;
  select round(sum(i.consumption_per_booking * i.unit_cost), 2) php, count(*) filter (where i.unit_cost is null) unpriced into v_sup from public.inventory_items i
   where i.property_id = p_property_id and i.is_active and i.is_consumable and not coalesce(i.is_optional, false) and i.consumption_per_booking > 0;
  select sum(u.kwh), min(u.d), max(u.d) into v_kwh, v_a, v_b from public.utility_daily_use_v1(p_property_id, v_today - 90, v_today - 1) u;
  select count(distinct d::date) into v_sold from public.advisor_stays_v1(p_property_id) s, generate_series(s.ci::timestamp, (s.co - 1)::timestamp, interval '1 day') d where d::date >= v_a and d::date <= v_b;
  select u.php_per_kwh into v_php from public.utility_rates u where u.effective_from <= v_today order by u.effective_from desc, u.created_at desc limit 1;
  if v_own ~ '^[0-9]{1,6}([.][0-9]+)?$' then v_rate.clean := v_own::numeric; v_rate.transport := 0; else v_own := null; end if;
  return jsonb_build_object('clean', v_rate.clean, 'transport', v_rate.transport, 'clean_own', v_own is not null, 'supplies', v_sup.php, 'supplies_unpriced', v_sup.unpriced,
    -- Airbnb's fee as it is now: the last 5 stays that show both figures, so a change shows within weeks
    'fee', (select round(sum(x.host_service_fee) / nullif(sum(x.host_payout + x.host_service_fee), 0), 5) from (select r.host_service_fee, r.host_payout from public.airbnb_reservations r
              where r.property_id = p_property_id and r.source = 'airbnb' and r.status in ('completed', 'confirmed') and r.host_payout > 0 and r.host_service_fee > 0 order by r.checkin_date desc limit 5) x),
    'power_night', case when v_sold >= 20 then round(v_kwh * v_php / v_sold, 2) end, 'power_from', v_a, 'power_to', v_b);
end;
$$;
revoke all on function public.advisor_costs_v1(uuid) from public, anon, authenticated, service_role;

create or replace function public.price_advisor_evidence_v1(p_property_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_today date := public.manila_today();
  v_hist date; v_stays jsonb; v_held jsonb; v_maybe jsonb; v_check jsonb; v_months jsonb;
begin
  perform public.admin_require('read_finance', p_property_id);
  select min(s.ci) into v_hist from public.advisor_stays_v1(p_property_id) s;

  select coalesce(jsonb_agg(jsonb_build_object('a', s.ci, 'b', s.co, 'ch', s.ch, 'on', s.booked, 'paid', s.paid, 'cut', s.cut) order by s.ci, s.co), '[]'::jsonb)
    into v_stays from public.advisor_stays_v1(p_property_id) s;

  -- nights that were closed: held = the reason is known, maybe = Airbnb shows the night as blocked and nobody said why
  with x as (
    select d::date n, bool_or(e.block_reason in ('brownout', 'maintenance', 'owner_use') and e.block_reason_source in ('auto', 'staff')) known
      from public.calendar_events e, generate_series(e.checkin_date::timestamp, (e.checkout_date - 1)::timestamp, interval '1 day') d
     where e.property_id = p_property_id and e.status = 'blocked' and e.checkout_date > e.checkin_date and d::date >= v_hist and d::date < v_today
     group by 1),
  f as (select x.* from x where not exists (select 1 from public.advisor_stays_v1(p_property_id) s where s.ci <= x.n and s.co > x.n))
  select coalesce(jsonb_agg(f.n order by f.n) filter (where f.known), '[]'::jsonb), coalesce(jsonb_agg(f.n order by f.n) filter (where f.known is not true), '[]'::jsonb) into v_held, v_maybe from f;

  -- the server's own totals, worked out apart from the list above: the app adds the list up again and shows no advice when the two differ
  select jsonb_build_object('nights', count(distinct d::date), 'paid', (select coalesce(sum(s.paid), 0) from public.advisor_stays_v1(p_property_id) s where s.ci < v_today))
    into v_check from public.advisor_stays_v1(p_property_id) t, generate_series(t.ci::timestamp, (t.co - 1)::timestamp, interval '1 day') d where d::date < v_today;

  -- Airbnb's months beside the payouts its e-mails announced, month by month as the money was sent
  select coalesce(jsonb_agg(jsonb_build_object('month', r.month, 'gross', r.gross, 'fee', r.fee, 'paid', r.paid, 'nights', r.nights,
           'app_paid', (select coalesce(sum(t.gross_amount), 0) from public.transactions t where t.property_id = p_property_id and t.txn_type = 'income' and t.status = 'confirmed' and t.source = 'airbnb_payout_email'
                          and t.transaction_date >= r.month and t.transaction_date < (r.month + interval '1 month')::date)) order by r.month), '[]'::jsonb)
    into v_months from public.airbnb_month_reports r where r.property_id = p_property_id;

  return jsonb_build_object('today', v_today, 'history_start', v_hist, 'stays', v_stays, 'held', v_held, 'maybe_closed', v_maybe, 'check', v_check, 'months', v_months,
    'costs', public.advisor_costs_v1(p_property_id),
    'settings', (select s.settings from public.price_advisor_settings s where s.property_id = p_property_id));
end;
$$;
revoke all on function public.price_advisor_evidence_v1(uuid) from public, anon, service_role;
grant execute on function public.price_advisor_evidence_v1(uuid) to authenticated;
comment on function public.price_advisor_evidence_v1(uuid) is 'What the price Advisor works from: stays without names or codes, closed nights, stay costs, Airbnb months beside the app payouts, shared settings. Read-only; read_finance only.';

create or replace function public.price_advisor_settings_save_v1(p_property_id uuid, p_settings jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null or not public.current_staff_authorized('publish_rate_policy', p_property_id) then
    raise exception using errcode = '42501', message = 'advisor settings denied';
  end if;
  if p_settings is null or jsonb_typeof(p_settings) <> 'object' or pg_column_size(p_settings) >= 8192 or p_settings - array['keep', 'over', 'sup', 'useExp', 'clean'] <> '{}'::jsonb
     or exists (select 1 from jsonb_each_text(p_settings) e where e.key in ('keep', 'over', 'sup', 'clean') and btrim(e.value) !~ '^([\u20b1]?[0-9][0-9, ]{0,9}([.][0-9]{1,2})?)?$') then -- a figure below nothing would hide a loss
    raise exception using errcode = '22023', message = 'invalid advisor settings';
  end if;
  insert into public.price_advisor_settings(property_id, settings, updated_by) values (p_property_id, p_settings, auth.uid())
    on conflict (property_id) do update set settings = price_advisor_settings.settings || excluded.settings, updated_at = now(), updated_by = excluded.updated_by;
  return (select s.settings from public.price_advisor_settings s where s.property_id = p_property_id);
end;
$$;
revoke all on function public.price_advisor_settings_save_v1(uuid, jsonb) from public, anon, service_role;
grant execute on function public.price_advisor_settings_save_v1(uuid, jsonb) to authenticated;
