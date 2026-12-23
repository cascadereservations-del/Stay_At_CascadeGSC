-- Release stay_times_fees_20270117: early check-in / late check-out. The window, the two caps, booking_times_set_v1, the payment link and its guard,
-- the fee lines written on confirm (once), the Airbnb mail times and the folio read.
-- Synthetic, invented data only (public repo), on a property private to this suite; every row is created here and goes with the closing rollback.
-- RPCs are called as the role that calls them in production; results are read back as the session owner.
--   users     c1 owner  c2 admin  c3 cleaner (all with access to the property)
--   dates     pg_temp.d(n) = today + n; every stay sits 800+ days out, clear of the other suites.
begin;
select plan(87);

create temp table st_env(stubbed boolean not null);
do $stub$
begin
  if to_regnamespace('net') is null and to_regclass('vault.decrypted_secrets') is null then
    create schema net;
    create function net.http_post(url text, body jsonb default '{}'::jsonb, params jsonb default '{}'::jsonb,
                                  headers jsonb default '{}'::jsonb, timeout_milliseconds integer default 5000)
      returns bigint language sql as 'select 1::bigint';
    create schema if not exists vault;
    create table vault.decrypted_secrets(name text, decrypted_secret text);
    insert into st_env values (true);
  else
    insert into st_env values (false);
  end if;
end $stub$;
-- This suite tests the shipped defaults, so the two keys 20270131000300 sets are taken out first (rolled back at the end).
update public.app_settings set value = value - 'early_max_hours' - 'max_guests' where key = 'booking_policy';
insert into public.app_settings(key, value) values ('house_times', '{"check_in": "14:00", "check_out": "12:00"}'::jsonb)
  on conflict (key) do update set value = excluded.value;
insert into public.app_settings(key, value) values ('airbnb_prep_nights', '0'::jsonb) on conflict (key) do update set value = excluded.value;

-- fixtures -------------------------------------------------------------------------------------------------------------------------------------------
insert into public.properties(id, name, is_active) values ('ab3f0000-0000-4000-8000-0000000000a1', 'Synthetic Stay Times', true);
insert into auth.users(id) values ('ab3f0000-0000-4000-8000-0000000000c1'), ('ab3f0000-0000-4000-8000-0000000000c2'), ('ab3f0000-0000-4000-8000-0000000000c3');
insert into public.staff_access_profiles(user_id, role, note) values
  ('ab3f0000-0000-4000-8000-0000000000c1', 'owner',   'Owner C1'),
  ('ab3f0000-0000-4000-8000-0000000000c2', 'admin',   'Admin C2'),
  ('ab3f0000-0000-4000-8000-0000000000c3', 'cleaner', 'Cleaner C3');
insert into public.staff_property_access(user_id, property_id)
select u, 'ab3f0000-0000-4000-8000-0000000000a1'::uuid
  from unnest(array['ab3f0000-0000-4000-8000-0000000000c1', 'ab3f0000-0000-4000-8000-0000000000c2', 'ab3f0000-0000-4000-8000-0000000000c3']::uuid[]) u;

create function pg_temp.d(n integer) returns date language sql as $$ select (now() at time zone 'Asia/Manila')::date + n $$;
create function pg_temp.u(n integer) returns uuid language sql as $$ select ('ab3f0000-0000-4000-8000-0000000000c' || n)::uuid $$;
create function pg_temp.claims(p_user uuid) returns text language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1', 'iat', extract(epoch from now())::bigint)::text, true)
$$;
create function pg_temp.p() returns uuid language sql as $$ select 'ab3f0000-0000-4000-8000-0000000000a1'::uuid $$;
create function pg_temp.win(p_ci integer, p_co integer, p_ex text default null) returns jsonb language sql as $$
  select public._stay_time_window_v1(pg_temp.d(p_ci), pg_temp.d(p_co), p_ex, pg_temp.p()) $$;
create function pg_temp.ts(p_user integer, p_uid text, p_in time, p_out time, p_reason text, p_key text) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  if p_user is null then perform set_config('request.jwt.claims', '', true); else perform pg_temp.claims(pg_temp.u(p_user)); end if;
  set local role authenticated;
  r := public.booking_times_set_v1(pg_temp.p(), p_uid, p_in, p_out, p_reason, p_key);
  reset role; return r;
end $f$;
create function pg_temp.lnk(p_user integer, p_payment uuid, p_adj uuid, p_reason text default 'synthetic link reason') returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.claims(pg_temp.u(p_user)); set local role authenticated;
  r := public.booking_payment_link_v1(p_payment, p_adj, p_reason);
  reset role; return r;
end $f$;
create function pg_temp.fol(p_booking uuid) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.claims(pg_temp.u(1)); set local role authenticated;
  r := public.staff_booking_folio_v1(pg_temp.p(), p_booking, null);
  reset role; return r;
end $f$;
create function pg_temp.rec(k text, p_day integer, p_phone text) returns uuid language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.claims(pg_temp.u(1)); set local role authenticated;
  r := public.record_offline_booking_v1(pg_temp.p(), pg_temp.d(p_day), pg_temp.d(p_day + 2), 'facebook', 'Synthetic ' || k, p_phone, null, 2, 4000, 4000, 'gcash_qr',
         upper(substr(md5(k), 1, 12)), null, null, false, null, 'stay-times-record-' || k);
  reset role;
  return (r ->> 'booking_id')::uuid;
end $f$;
create function pg_temp.cha(p_booking uuid, p_kind text, p_amount numeric, p_hours numeric, p_reason text, p_key text) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.claims(pg_temp.u(1)); set local role authenticated;
  r := public.booking_charge_add_v1(p_booking, p_kind, p_amount, p_hours, null, p_reason, null, null,
                                    (select folio_version from public.booking_inquiries where id = p_booking), p_key);
  reset role; return r;
end $f$;
create function pg_temp.pay(p_booking uuid, p_amount numeric, p_key text) returns uuid language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.claims(pg_temp.u(1)); set local role authenticated;
  r := public.booking_payment_add_v1(p_booking, 'stay', p_amount, 'gcash_qr', upper(substr(md5(p_key), 1, 12)), null, p_key);
  reset role;
  return (select p.id from public.booking_payments p where p.idempotency_key = p_key);
end $f$;
create function pg_temp.site(p_id uuid, p_day integer, p_in time, p_out time, p_deposit numeric) returns void language sql as $$
  insert into public.calendar_events(property_id, uid, source, status, recon_status, checkin_date, checkout_date, guest_name, raw_summary)
  values (pg_temp.p(), 'direct:' || p_id::text, 'direct', 'blocked', 'manual_entry', pg_temp.d(p_day), pg_temp.d(p_day + 2), 'Synthetic Site', 'Direct booking (pending review)');
  insert into public.booking_inquiries(id, property_id, guest_name, guest_phone, checkin_date, checkout_date, pax, status, source, total_amount, deposit_amount,
                                       requested_checkin_time, requested_checkout_time)
  values (p_id, pg_temp.p(), 'Synthetic Site', '0999000' || substr(md5(p_id::text), 1, 4), pg_temp.d(p_day), pg_temp.d(p_day + 2), 2, 'pending', 'direct', 4000, p_deposit, p_in, p_out);
$$;
create function pg_temp.lines(p_booking uuid) returns text language sql as $$
  select coalesce(string_agg(a.kind || ':' || a.amount_delta || ':' || coalesce(a.policy_clause, '-'), ',' order by a.kind, a.created_at), '')
    from public.booking_adjustments a where a.booking_id = p_booking and a.kind <> 'base_quote' $$;
create function pg_temp.cal(p_uid text) returns text language sql as $$
  select coalesce(to_char(c.checkin_time, 'HH24:MI'), '-') || '/' || coalesce(to_char(c.checkout_time, 'HH24:MI'), '-')
    from public.calendar_events c where c.property_id = pg_temp.p() and c.uid = p_uid $$;

create temp table sr(k text primary key, v jsonb);
create temp table sid(k text primary key, id uuid);

-- the neighbours of the window tests
insert into public.calendar_events(property_id, uid, source, status, recon_status, checkin_date, checkout_date, guest_name, raw_summary) values
  (pg_temp.p(), 'stf-airbnb-A@synthetic', 'airbnb', 'confirmed', 'pending', pg_temp.d(800), pg_temp.d(803), 'Synthetic A', 'Reserved'),
  (pg_temp.p(), 'direct:ab3f0b00-0000-4000-8000-00000000000b', 'direct', 'blocked', 'manual_entry', pg_temp.d(805), pg_temp.d(807), 'Synthetic B', 'Direct booking (pending review)'),
  (pg_temp.p(), 'stf-airbnb-gone@synthetic', 'airbnb', 'cancelled', 'pending', pg_temp.d(808), pg_temp.d(810), 'Synthetic Gone', 'Reserved'),
  (pg_temp.p(), 'stf-manual-block', 'manual', 'blocked', 'admin_block', pg_temp.d(811), pg_temp.d(812), null, 'Owner block'),
  (pg_temp.p(), 'stf-airbnb-C@synthetic', 'airbnb', 'confirmed', 'pending', pg_temp.d(830), pg_temp.d(833), 'Synthetic C', 'Reserved');

-- 1. shape and grants (12) ---------------------------------------------------------------------------------------------------------------------------
select has_column('public', 'booking_payments', 'adjustment_id', 'booking_payments.adjustment_id exists');
select has_column('public', 'booking_inquiries', 'requested_checkin_time', 'booking_inquiries.requested_checkin_time exists');
select has_column('public', 'booking_inquiries', 'requested_checkout_time', 'booking_inquiries.requested_checkout_time exists');
select ok((select relrowsecurity from pg_class where oid = 'public.stay_time_changes'::regclass)
          and not has_table_privilege('anon', 'public.stay_time_changes', 'select')
          and not has_table_privilege('authenticated', 'public.stay_time_changes', 'insert'), 'stay_time_changes: RLS on, closed to anon, no client writes');
select ok(has_function_privilege('authenticated', 'public.booking_times_set_v1(uuid,text,time,time,text,text)', 'execute')
          and not has_function_privilege('anon', 'public.booking_times_set_v1(uuid,text,time,time,text,text)', 'execute'), 'booking_times_set_v1: authenticated, not anon');
select ok(has_function_privilege('authenticated', 'public.booking_payment_link_v1(uuid,uuid,text)', 'execute')
          and not has_function_privilege('anon', 'public.booking_payment_link_v1(uuid,uuid,text)', 'execute'), 'booking_payment_link_v1: authenticated, not anon');
select ok(has_function_privilege('service_role', 'public.stay_time_quote_v1(date,date,uuid)', 'execute')
          and not has_function_privilege('anon', 'public.stay_time_quote_v1(date,date,uuid)', 'execute')
          and not has_function_privilege('authenticated', 'public.stay_time_quote_v1(date,date,uuid)', 'execute'), 'stay_time_quote_v1: service_role only');
select ok(has_function_privilege('service_role', 'public.airbnb_stay_times_set_v1(uuid,date,date,time,time)', 'execute')
          and not has_function_privilege('anon', 'public.airbnb_stay_times_set_v1(uuid,date,date,time,time)', 'execute')
          and not has_function_privilege('authenticated', 'public.airbnb_stay_times_set_v1(uuid,date,date,time,time)', 'execute'), 'airbnb_stay_times_set_v1: service_role only');
select ok(not has_function_privilege('authenticated', 'public._stay_time_window_v1(date,date,text,uuid)', 'execute')
          and not has_function_privilege('service_role', 'public._stay_time_window_v1(date,date,text,uuid)', 'execute')
          and not has_function_privilege('anon', 'public._stay_time_window_v1(date,date,text,uuid)', 'execute'), '_stay_time_window_v1 is internal');
select ok((select p.prosecdef and coalesce(p.proconfig @> array['search_path=""'], false) from pg_proc p
            where p.oid = 'public.booking_times_set_v1(uuid,text,time,time,text,text)'::regprocedure), 'booking_times_set_v1 is definer with an empty search_path');
select is((public._booking_policy_v1() ->> 'early_max_hours') || '|' || (public._booking_policy_v1() ->> 'late_max_hours'), '2|2', 'the policy carries the two caps, 2 h each');
select is((select count(*)::int from pg_trigger where tgname in ('booking_add_stay_time_fees', 'calendar_direct_stay_times', 'booking_payment_adjustment_guard')),
          3, 'the confirm hook, the calendar hook and the payment guard are installed');

-- 2. the window (11) ---------------------------------------------------------------------------------------------------------------------------------
select is(pg_temp.win(820, 822) - array['check_in', 'check_out', 'early_max_hours', 'late_max_hours'],
          '{"early_open": true, "late_open": true, "earliest_in": "12:00:00", "latest_out": "14:00:00"}'::jsonb, 'free both sides: in from 12:00, out by 14:00');
select is((pg_temp.win(803, 805) ->> 'early_open')::boolean, false, 'early is closed when another stay checks out on the check-in day');
select is(pg_temp.win(803, 805) ->> 'earliest_in', '14:00:00', 'closed early: the earliest check-in is the house time');
select is((pg_temp.win(803, 805) ->> 'late_open')::boolean, false, 'late is closed when another stay (a pending direct hold) checks in on the check-out day');
select is(pg_temp.win(803, 805) ->> 'latest_out', '12:00:00', 'closed late: the latest check-out is the house time');
select is((pg_temp.win(803, 805, 'stf-airbnb-A@synthetic') ->> 'early_open')::boolean, true, 'the excluded uid does not close the window');
select is((pg_temp.win(810, 815) ->> 'early_open')::boolean, true, 'a cancelled stay does not close the window');
select is((pg_temp.win(812, 815) ->> 'early_open')::boolean, true, 'a manual block is not a stay');
select is(pg_temp.win(803, 803), null, 'no window for a stay of no nights');
select is(public.stay_time_quote_v1(pg_temp.d(820), pg_temp.d(822), pg_temp.p()) ->> 'early_fee_per_hour'
          || '|' || (public.stay_time_quote_v1(pg_temp.d(820), pg_temp.d(822), pg_temp.p()) ->> 'late_fee_per_hour'), '100|200', 'the quote carries the per-hour prices');
select is(public.stay_time_quote_v1(pg_temp.d(820), pg_temp.d(822), pg_temp.p()) ->> 'earliest_in', '12:00:00', 'the quote carries the window');

-- 3. the caps in the policy (5) ----------------------------------------------------------------------------------------------------------------------
create function pg_temp.pol(p_user integer, p_key text, p_value jsonb) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.claims(pg_temp.u(p_user)); set local role authenticated;
  r := public.booking_policy_set_v1(p_key, p_value, 'synthetic test change');
  reset role; return r;
end $f$;
select is(pg_temp.pol(2, 'early_max_hours', '3'::jsonb) ->> 'outcome', 'denied', 'an admin cannot change a cap');
select is(pg_temp.pol(1, 'early_max_hours', '13'::jsonb) ->> 'field', 'value', 'a cap above 12 hours is refused');
select is(pg_temp.pol(1, 'late_max_hours', '1.5'::jsonb) ->> 'field', 'value', 'a cap is whole hours');
select is(pg_temp.pol(1, 'early_max_hours', '3'::jsonb) ->> 'outcome', 'saved', 'the owner changes the early cap');
select is(pg_temp.win(820, 822) ->> 'earliest_in', '11:00:00', 'the window follows the cap');
select pg_temp.pol(1, 'early_max_hours', '2'::jsonb);

-- 4. booking_times_set_v1 (22) -----------------------------------------------------------------------------------------------------------------------
insert into sid values ('X', pg_temp.rec('X', 803, '09990003001'));   -- direct, 803-805: an Airbnb stay leaves on 803, a pending hold arrives on 805
insert into sid values ('Y', pg_temp.rec('Y', 820, '09990003002'));   -- direct, 820-822: no neighbours
create function pg_temp.xuid(k text) returns text language sql as $$
  select c.uid from public.calendar_events c join sid on sid.k = $1
   where c.property_id = pg_temp.p() and c.uid in ('direct:' || sid.id::text, 'cascade-direct-' || sid.id::text) and c.status = 'confirmed' limit 1 $$;
select isnt(pg_temp.xuid('Y'), null, 'the recorded booking has a confirmed calendar row');
create temp table st_lines as select count(*)::int as n from public.booking_adjustments a join sid on sid.id = a.booking_id;

select is(pg_temp.ts(3, pg_temp.xuid('Y'), '12:00', '13:00', 'synthetic early arrival', 'st-times-key-0000001') ->> 'outcome', 'denied', 'a cleaner cannot set stay times');
select is(pg_temp.ts(null, pg_temp.xuid('Y'), '12:00', '13:00', 'synthetic early arrival', 'st-times-key-0000001') ->> 'outcome', 'denied', 'no sign-in, no change');
select is(pg_temp.ts(2, pg_temp.xuid('Y'), '12:15', '13:00', 'synthetic early arrival', 'st-times-key-0000001') ->> 'field', 'checkin_time', 'times are whole or half hours');
select is(pg_temp.ts(2, pg_temp.xuid('Y'), '12:00', '13:00', 'no', 'st-times-key-0000001') ->> 'field', 'reason', 'a reason is needed');
select is(pg_temp.ts(2, pg_temp.xuid('Y'), '12:00', '13:00', 'synthetic early arrival', 'short') ->> 'field', 'idempotency_key', 'an idempotency key is needed');
select is(pg_temp.ts(2, 'stf-nothing@synthetic', '12:00', '13:00', 'synthetic early arrival', 'st-times-key-0000009') ->> 'outcome', 'not_found', 'an unknown stay is not found');

insert into sr values ('y1', pg_temp.ts(2, pg_temp.xuid('Y'), '12:00', '13:00', 'synthetic early arrival', 'st-times-key-0000001'));
select is((select v ->> 'outcome' from sr where k = 'y1') || '|' || (select v ->> 'kind' from sr where k = 'y1'), 'saved|direct', 'an admin saves the times of a direct stay');
select is(pg_temp.cal(pg_temp.xuid('Y')), '12:00/13:00', 'the times are on the calendar row');
select is((select concat_ws('|', v ->> 'early_hours', v ->> 'late_hours') from sr where k = 'y1'), '2|1', 'two hours early, one hour late');
select is((select v -> 'fee_due' from sr where k = 'y1') - array['early_per_hour', 'late_per_hour'],
          '{"fee_early_checkin": 200, "fee_late_checkout": 200, "total": 400}'::jsonb, 'fee due: hours x rate, nothing waived');
select is((select (v ->> 'clash')::boolean from sr where k = 'y1'), false, 'no neighbour, no clash');
select is((select count(*)::int from public.booking_adjustments a join sid on sid.id = a.booking_id), (select n from st_lines), 'saving times writes no money line');
select is((select concat_ws('|', source, to_char(checkin_time_after, 'HH24:MI'), to_char(checkout_time_after, 'HH24:MI'), (actor = pg_temp.u(2))::text)
             from public.stay_time_changes where idempotency_key = 'st-times-key-0000001'), 'staff|12:00|13:00|true', 'the change is logged with who made it');
select is(pg_temp.ts(2, pg_temp.xuid('Y'), '12:00', '13:00', 'synthetic early arrival', 'st-times-key-0000001') ->> 'already_processed', 'true', 'the same call again is already processed');
select is(pg_temp.ts(2, pg_temp.xuid('Y'), '11:00', '13:00', 'synthetic early arrival', 'st-times-key-0000001') ->> 'field', 'idempotency_key', 'a reused key with another request is refused');
select is(pg_temp.ts(1, pg_temp.xuid('Y'), '12:30', null, 'synthetic half hour', 'st-times-key-0000002') ->> 'early_hours', '1.5', 'a half hour is accepted');
select is(pg_temp.cal(pg_temp.xuid('Y')), '12:30/-', 'null puts the check-out back on the house time');

insert into sr values ('x1', pg_temp.ts(1, pg_temp.xuid('X'), '12:00', '14:00', 'synthetic clash both sides', 'st-times-key-0000003'));
select is((select concat_ws('|', v ->> 'outcome', v ->> 'clash', v ->> 'clash_early', v ->> 'clash_late') from sr where k = 'x1'), 'saved|true|true|true',
          'staff may save over a clash, and the answer says so on each side');
select is(pg_temp.cal(pg_temp.xuid('X')), '12:00/14:00', 'the clashing times are saved');
select is(pg_temp.ts(1, pg_temp.xuid('X'), '10:00', null, 'synthetic beyond the cap', 'st-times-key-0000004') ->> 'beyond_caps', 'true', 'past the guest cap is flagged');

insert into sr values ('a1', pg_temp.ts(2, 'stf-airbnb-A@synthetic', null, '13:00', 'synthetic airbnb late', 'st-times-key-0000005'));
select is((select concat_ws('|', v ->> 'outcome', v ->> 'kind', v ->> 'fees_collected_by', coalesce(v ->> 'fee_due', 'none'), v ->> 'late_hours') from sr where k = 'a1'),
          'saved|airbnb|airbnb|none|1', 'an Airbnb stay: times saved, no fee due (Airbnb collects)');
select is(pg_temp.cal('stf-airbnb-A@synthetic'), '-/13:00', 'the Airbnb row carries the time');

-- 5. the Airbnb mail (5) -----------------------------------------------------------------------------------------------------------------------------
select is(public.airbnb_stay_times_set_v1(pg_temp.p(), pg_temp.d(830), pg_temp.d(833), '15:00', '11:00') ->> 'outcome', 'saved', 'the mail times go onto the stay found by its dates');
select is(pg_temp.cal('stf-airbnb-C@synthetic'), '15:00/11:00', 'the calendar row carries the mail times');
select is(public.airbnb_stay_times_set_v1(pg_temp.p(), pg_temp.d(830), pg_temp.d(833), '15:00', null) ->> 'outcome', 'no_change', 'the same times again change nothing');
select is(public.airbnb_stay_times_set_v1(pg_temp.p(), pg_temp.d(800), pg_temp.d(803), '14:00', '12:00') ->> 'outcome', 'kept_staff_times', 'a time staff saved is never overwritten by a mail');
select is(public.airbnb_stay_times_set_v1(pg_temp.p(), pg_temp.d(840), pg_temp.d(842), '14:00', '12:00') ->> 'outcome', 'no_stay', 'no stay on those dates: nothing written');

-- 6. the payment link (14) ---------------------------------------------------------------------------------------------------------------------------
insert into sr values ('late', pg_temp.cha((select id from sid where k = 'Y'), 'fee_late_checkout', null, 2, null, 'st-charge-late-0000001'));
insert into sr values ('other', pg_temp.cha((select id from sid where k = 'Y'), 'fee_other', 300, null, 'synthetic towels', 'st-charge-othr-0000001'));
insert into sr values ('xfee', pg_temp.cha((select id from sid where k = 'X'), 'fee_other', 150, null, 'synthetic other booking', 'st-charge-xfee-0000001'));
insert into sid values ('late', (select (v ->> 'adjustment_id')::uuid from sr where k = 'late')),
                       ('other', (select (v ->> 'adjustment_id')::uuid from sr where k = 'other')),
                       ('xfee', (select (v ->> 'adjustment_id')::uuid from sr where k = 'xfee')),
                       ('base', (select a.id from public.booking_adjustments a join sid s on s.k = 'Y' and a.booking_id = s.id where a.kind = 'base_quote'));
create function pg_temp.rev(p_adj uuid, p_key text) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.claims(pg_temp.u(1)); set local role authenticated;
  r := public.booking_charge_reverse_v1(p_adj, 'synthetic reversal', p_key);
  reset role; return r;
end $f$;
insert into sr values ('rev', pg_temp.rev((select id from sid where k = 'other'), 'st-charge-rev-00000001'));
select is((select v ->> 'outcome' from sr where k = 'rev'), 'reversed', 'the other fee is reversed (fixture)');
insert into sid values ('pay', pg_temp.pay((select id from sid where k = 'Y'), 400, 'st-payment-key-000001'));
select isnt((select id from sid where k = 'pay'), null, 'a stay payment of 400 is recorded (fixture)');

select is(pg_temp.lnk(3, (select id from sid where k = 'pay'), (select id from sid where k = 'late')) ->> 'outcome', 'denied', 'a cleaner cannot link a payment');
select is(pg_temp.lnk(1, (select id from sid where k = 'pay'), (select id from sid where k = 'late'), 'x') ->> 'field', 'reason', 'a link needs a reason');
select is(pg_temp.lnk(1, (select id from sid where k = 'pay'), (select id from sid where k = 'xfee')) ->> 'rule', 'adjustment_booking', 'a fee line of another booking is refused');
select is(pg_temp.lnk(1, (select id from sid where k = 'pay'), (select id from sid where k = 'base')) ->> 'rule', 'adjustment_kind', 'a line that is not a fee is refused');
select is(pg_temp.lnk(1, (select id from sid where k = 'pay'), (select id from sid where k = 'other')) ->> 'rule', 'adjustment_reversed', 'a reversed fee line is refused');
select throws_ok(format('update public.booking_payments set adjustment_id = %L where id = %L', (select id from sid where k = 'base'), (select id from sid where k = 'pay')),
                 '23514', null, 'the guard holds for a direct write too');
insert into sr values ('lnk', pg_temp.lnk(2, (select id from sid where k = 'pay'), (select id from sid where k = 'late')));
select is((select v ->> 'outcome' from sr where k = 'lnk'), 'linked', 'an admin links the payment to the late check-out line');
select is((select concat_ws('|', (adjustment_id = (select id from sid where k = 'late'))::text, (adjustment_linked_by = pg_temp.u(2))::text, adjustment_link_reason)
             from public.booking_payments where id = (select id from sid where k = 'pay')), 'true|true|synthetic link reason', 'the link keeps who and why');
select is(pg_temp.lnk(2, (select id from sid where k = 'pay'), (select id from sid where k = 'late')) ->> 'outcome', 'no_change', 'linking again changes nothing');

-- 7. the folio read shows what is paid (6) -----------------------------------------------------------------------------------------------------------
insert into sr values ('f1', pg_temp.fol((select id from sid where k = 'Y')));
select is((select l -> 'paid_by_payment_ids' from sr, jsonb_array_elements(v -> 'lines') l where k = 'f1' and l ->> 'id' = (select id::text from sid where k = 'late')),
          jsonb_build_array((select id from sid where k = 'pay')), 'the fee line lists the payment that pays it');
select is((select (l ->> 'paid')::boolean from sr, jsonb_array_elements(v -> 'lines') l where k = 'f1' and l ->> 'id' = (select id::text from sid where k = 'late')),
          true, 'a 400 payment pays the 400 late check-out line');
select is((select (l ->> 'paid')::boolean from sr, jsonb_array_elements(v -> 'lines') l where k = 'f1' and l ->> 'id' = (select id::text from sid where k = 'base')),
          false, 'a line no payment names is not paid');
select is((select p ->> 'adjustment_id' from sr, jsonb_array_elements(v -> 'payments') p where k = 'f1' and p ->> 'id' = (select id::text from sid where k = 'pay')),
          (select id::text from sid where k = 'late'), 'the payment carries its fee line');
select is((select v -> 'fees' ->> 'early_max_hours' from sr where k = 'f1'), '2', 'the fees block carries the caps');
select is(pg_temp.lnk(1, (select id from sid where k = 'pay'), null) ->> 'outcome', 'unlinked', 'the owner unlinks it');
select is((select (l ->> 'paid')::boolean from jsonb_array_elements(pg_temp.fol((select id from sid where k = 'Y')) -> 'lines') l
            where l ->> 'id' = (select id::text from sid where k = 'late')), false, 'unlinked, the line is no longer paid');

-- 8. confirmed with requested times: the fee lines, once (12) ------------------------------------------------------------------------------------------
--   S: the site asked 4,400 (4,000 stay + 200 early 2 h + 200 late 1 h); the booking is confirmed first, the calendar row after it
select pg_temp.site('ab3f0500-0000-4000-8000-000000000005', 850, '12:00', '13:00', 4400);
select is(pg_temp.lines('ab3f0500-0000-4000-8000-000000000005'), '', 'a pending request carries no fee line');
update public.booking_inquiries set status = 'confirmed' where id = 'ab3f0500-0000-4000-8000-000000000005';
select is(pg_temp.lines('ab3f0500-0000-4000-8000-000000000005'), 'fee_early_checkin:200.00:booked_on_site,fee_late_checkout:200.00:booked_on_site',
          'on confirm: one early and one late line at hours x rate, booked on the site');
select is((select total_amount from public.booking_inquiries where id = 'ab3f0500-0000-4000-8000-000000000005'), 4400.00::numeric(10,2), 'the total follows the lines');
select is((select string_agg(p.amount::text, ',') from public.booking_payments p where p.booking_id = 'ab3f0500-0000-4000-8000-000000000005'), '4400.00',
          'payment row 1 is written after the fees, so the 4,400 paid is not cut to the 4,000 stay');
select is((public._folio_money_v1('ab3f0500-0000-4000-8000-000000000005') ->> 'owed')::numeric, 0::numeric, 'nothing is owed');
update public.calendar_events set uid = 'cascade-direct-ab3f0500-0000-4000-8000-000000000005', status = 'confirmed'
 where uid = 'direct:ab3f0500-0000-4000-8000-000000000005';
select is(pg_temp.cal('cascade-direct-ab3f0500-0000-4000-8000-000000000005'), '12:00/13:00', 'a calendar row confirmed after the booking takes the requested times');
select is(public._stay_time_fees_add_v1('ab3f0500-0000-4000-8000-000000000005'), 0, 'run again, it adds nothing');
select is((select count(*)::int from public.booking_adjustments where booking_id = 'ab3f0500-0000-4000-8000-000000000005' and policy_clause = 'booked_on_site'), 2,
          'the fee lines exist exactly once');
select is((select count(*)::int from public.follow_up_tasks where source_ref like 'ab3f0500-0000-4000-8000-000000000005:%'), 0, 'the confirm hook opens no outside-the-sheet task');

--   T: the calendar row is confirmed first, the booking after it
select pg_temp.site('ab3f0700-0000-4000-8000-000000000007', 860, '13:00', null, 4100);
update public.calendar_events set status = 'confirmed' where uid = 'direct:ab3f0700-0000-4000-8000-000000000007';
select is(pg_temp.cal('direct:ab3f0700-0000-4000-8000-000000000007'), '-/-', 'a pending booking gives its calendar row no time');
update public.booking_inquiries set status = 'confirmed' where id = 'ab3f0700-0000-4000-8000-000000000007';
select is(pg_temp.cal('direct:ab3f0700-0000-4000-8000-000000000007') || '|' || pg_temp.lines('ab3f0700-0000-4000-8000-000000000007'),
          '13:00/-|fee_early_checkin:100.00:booked_on_site', 'confirmed later: the time goes onto the row and one early line is written');

--   U: requested times equal to the house times cost nothing
select pg_temp.site('ab3f0900-0000-4000-8000-000000000009', 870, '14:00', '12:00', 4000);
update public.booking_inquiries set status = 'confirmed' where id = 'ab3f0900-0000-4000-8000-000000000009';
select is(pg_temp.lines('ab3f0900-0000-4000-8000-000000000009') || '|' || (select total_amount from public.booking_inquiries where id = 'ab3f0900-0000-4000-8000-000000000009'),
          '|4000.00', 'the house times are no fee');

-- 9. the whole-hours rule on a guest request (1) -----------------------------------------------------------------------------------------------------
select throws_ok($$insert into public.booking_inquiries(property_id, guest_name, checkin_date, checkout_date, status, source, total_amount, requested_checkin_time)
                   values ('ab3f0000-0000-4000-8000-0000000000a1', 'Synthetic Half', (now() at time zone 'Asia/Manila')::date + 880,
                           (now() at time zone 'Asia/Manila')::date + 882, 'pending', 'direct', 4000, '12:30')$$,
                 '23514', null, 'a guest request is whole hours');

select * from finish();
rollback;
