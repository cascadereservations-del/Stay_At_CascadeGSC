-- Release booking_folio_20261227 (lane A of "edit booking"): booking_adjustments, the folio money model, the nine RPCs, the triggers and the soft guard.
-- Synthetic, invented data only (public repo), on a property private to this suite; every row is created here and goes with the closing rollback.
-- RPCs are called as the role that calls them in production; results are read back as the session owner.
--   users     c1 owner  c2 admin  c3 cleaner (all with access to the property)
--   bookings  recorded through record_offline_booking_v1 (the real confirm path, so every trigger fires), 2 nights, 4000 each
-- NOT RUN by the lane that wrote it (no database on that machine): the orchestrator runs it in the rehearsal and fixes any fixture drift.
begin;
select plan(167);

create temp table bp_env(stubbed boolean not null);
do $stub$
begin
  if to_regnamespace('net') is null and to_regclass('vault.decrypted_secrets') is null then
    create schema net;
    create table net.bp_calls(url text, headers jsonb, body jsonb);
    create function net.http_post(url text, body jsonb default '{}'::jsonb, params jsonb default '{}'::jsonb,
                                  headers jsonb default '{}'::jsonb, timeout_milliseconds integer default 5000)
      returns bigint language sql as 'insert into net.bp_calls values ($1, $4, $2); select 1::bigint';
    create schema if not exists vault;
    create table vault.decrypted_secrets(name text, decrypted_secret text);
    insert into vault.decrypted_secrets values ('cascade_cron_shared_secret', 'synthetic-secret-value');
    insert into bp_env values (true);
  else
    insert into bp_env values (false);
  end if;
end $stub$;
insert into public.app_settings(key, value) values ('airbnb_prep_nights', '0'::jsonb) on conflict (key) do update set value = excluded.value;

-- fixtures -------------------------------------------------------------------------------------------------------------------------------------------
insert into public.properties(id, name, is_active) values ('ab2f0000-0000-4000-8000-0000000000a1', 'Synthetic Booking Folio', true);
insert into auth.users(id) values ('ab2f0000-0000-4000-8000-0000000000c1'), ('ab2f0000-0000-4000-8000-0000000000c2'), ('ab2f0000-0000-4000-8000-0000000000c3');
insert into public.staff_access_profiles(user_id, role, note) values
  ('ab2f0000-0000-4000-8000-0000000000c1', 'owner',   'Owner C1'),
  ('ab2f0000-0000-4000-8000-0000000000c2', 'admin',   'Admin C2'),
  ('ab2f0000-0000-4000-8000-0000000000c3', 'cleaner', 'Cleaner C3');
insert into public.staff_property_access(user_id, property_id)
select u, 'ab2f0000-0000-4000-8000-0000000000a1'::uuid
  from unnest(array['ab2f0000-0000-4000-8000-0000000000c1', 'ab2f0000-0000-4000-8000-0000000000c2', 'ab2f0000-0000-4000-8000-0000000000c3']::uuid[]) u;

create function pg_temp.today() returns date language sql as $$ select (now() at time zone 'Asia/Manila')::date $$;
create function pg_temp.bid(k text) returns uuid language sql as $$ select md5('offline-v1|' || k)::uuid $$;
create function pg_temp.claims(p_user uuid) returns text language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1', 'iat', extract(epoch from now())::bigint)::text, true)
$$;
create function pg_temp.u(n integer) returns uuid language sql as $$ select ('ab2f0000-0000-4000-8000-0000000000c' || n)::uuid $$;
create function pg_temp.ver(p_booking uuid) returns integer language sql as $$ select folio_version from public.booking_inquiries where id = p_booking $$;
create function pg_temp.mny(p_booking uuid, p_key text) returns numeric language sql as $$ select (public._folio_money_v1(p_booking) ->> p_key)::numeric $$;

create function pg_temp.rec(k text, p_day integer, p_phone text, p_paid numeric, p_method text default 'gcash_qr', p_ref text default null) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.claims(pg_temp.u(1));
  set local role authenticated;
  r := public.record_offline_booking_v1('ab2f0000-0000-4000-8000-0000000000a1', pg_temp.today() + p_day, pg_temp.today() + p_day + 2, 'facebook',
         'Synthetic ' || k, p_phone, null, 2, 4000, p_paid, p_method, coalesce(p_ref, upper(substr(md5(k), 1, 12))),
         case when p_method = 'cash' then 'cash handed over, synthetic' end, null, false, null, k);
  reset role;
  return r;
end $f$;

create function pg_temp.fol(p_user integer, p_booking uuid) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.claims(pg_temp.u(p_user)); set local role authenticated;
  r := public.staff_booking_folio_v1('ab2f0000-0000-4000-8000-0000000000a1', p_booking, null);
  reset role; return r;
end $f$;
create function pg_temp.chg(p_user integer, p_booking uuid, p_ci date, p_co date, p_commit boolean, p_ver integer, p_quoted numeric, p_override numeric,
                            p_uids text[], p_reason text, p_key text, p_reverts uuid default null) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.claims(pg_temp.u(p_user)); set local role authenticated;
  r := public.booking_change_v1(p_booking, p_ci, p_co, p_commit, p_ver, p_quoted, p_override, p_uids, p_reason, p_key, p_reverts);
  reset role; return r;
end $f$;
create function pg_temp.can(p_user integer, p_booking uuid, p_code text, p_commit boolean, p_ver integer, p_kept numeric, p_override numeric, p_note text, p_key text)
  returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.claims(pg_temp.u(p_user)); set local role authenticated;
  r := public.booking_cancel_v1(p_booking, p_code, p_commit, p_ver, p_kept, p_override, p_note, p_key);
  reset role; return r;
end $f$;
create function pg_temp.reo(p_user integer, p_booking uuid, p_ver integer, p_reason text, p_key text) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.claims(pg_temp.u(p_user)); set local role authenticated;
  r := public.booking_reopen_v1(p_booking, p_ver, p_reason, p_key);
  reset role; return r;
end $f$;
create function pg_temp.cha(p_user integer, p_booking uuid, p_kind text, p_amount numeric, p_hours numeric, p_waive numeric, p_reason text, p_take text,
                            p_report uuid, p_ver integer, p_key text) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.claims(pg_temp.u(p_user)); set local role authenticated;
  r := public.booking_charge_add_v1(p_booking, p_kind, p_amount, p_hours, p_waive, p_reason, p_take, p_report, p_ver, p_key);
  reset role; return r;
end $f$;
create function pg_temp.chr(p_user integer, p_adj uuid, p_reason text, p_key text) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.claims(pg_temp.u(p_user)); set local role authenticated;
  r := public.booking_charge_reverse_v1(p_adj, p_reason, p_key);
  reset role; return r;
end $f$;
create function pg_temp.dep(p_user integer, p_booking uuid, p_amount numeric, p_ver integer, p_key text) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.claims(pg_temp.u(p_user)); set local role authenticated;
  r := public.booking_deposit_apply_v1(p_booking, p_amount, p_ver, p_key);
  reset role; return r;
end $f$;
create function pg_temp.rfd(p_user integer, p_booking uuid, p_kind text, p_amount numeric, p_method text, p_ref text, p_of uuid, p_key text)
  returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.claims(pg_temp.u(p_user)); set local role authenticated;
  r := public.booking_refund_record_v1(p_booking, p_kind, p_amount, p_method, p_ref, pg_temp.today(), p_of, p_key);
  reset role; return r;
end $f$;
create function pg_temp.pay(p_booking uuid, p_amount numeric, p_key text, p_kind text default 'stay', p_ref text default null) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.claims(pg_temp.u(1)); set local role authenticated;
  r := public.booking_payment_add_v1(p_booking, p_kind, p_amount, 'gcash_qr', coalesce(p_ref, upper(substr(md5(p_key), 1, 12))), null, p_key);
  reset role; return r;
end $f$;
create function pg_temp.pol(p_user integer, p_key text, p_value jsonb) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.claims(pg_temp.u(p_user)); set local role authenticated;
  r := public.booking_policy_set_v1(p_key, p_value, 'synthetic test change');
  reset role; return r;
end $f$;

create temp table fr(k text primary key, v jsonb);

-- 1. shape, RLS and grants (14) ----------------------------------------------------------------------------------------------------------------------
select has_table('public', 'booking_adjustments', 'booking_adjustments exists');
select has_table('public', 'guest_prefill_log', 'guest_prefill_log exists');
select ok((select relrowsecurity from pg_class where oid = 'public.booking_adjustments'::regclass), 'RLS is on for booking_adjustments');
select ok((select relrowsecurity from pg_class where oid = 'public.guest_prefill_log'::regclass), 'RLS is on for guest_prefill_log');
select is((select string_agg(r || ':' || p, ',' order by r, p)
             from unnest(array['anon', 'authenticated', 'service_role']) r, unnest(array['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE']) p
            where has_table_privilege(r, 'public.booking_adjustments', p)),
  'authenticated:SELECT,service_role:SELECT', 'booking_adjustments: read only for signed-in staff and the service role');
select is((select count(*)::int from pg_policy where polrelid = 'public.booking_adjustments'::regclass and polcmd = 'r'), 1, 'one read policy on booking_adjustments');
create temp view bf_fn as
  select p.proname, p.prosecdef, p.proconfig,
         concat_ws('+', case when has_function_privilege('anon', p.oid, 'execute') then 'anon' end,
                        case when has_function_privilege('authenticated', p.oid, 'execute') then 'auth' end,
                        case when has_function_privilege('service_role', p.oid, 'execute') then 'service' end) as callers
    from pg_proc p where p.pronamespace = 'public'::regnamespace
     and p.proname in ('staff_booking_folio_v1', 'booking_policy_set_v1', 'booking_change_v1', 'booking_cancel_v1', 'booking_reopen_v1',
                       'booking_charge_add_v1', 'booking_charge_reverse_v1', 'booking_deposit_apply_v1', 'booking_refund_record_v1');
select is((select string_agg(proname || '=' || callers, ',' order by proname collate "C") from bf_fn),
  'booking_cancel_v1=auth,booking_change_v1=auth,booking_charge_add_v1=auth,booking_charge_reverse_v1=auth,booking_deposit_apply_v1=auth,booking_policy_set_v1=auth,booking_refund_record_v1=auth,booking_reopen_v1=auth,staff_booking_folio_v1=auth',
  'each RPC is callable by signed-in staff only, none by anon or the service role');
select is((select count(*)::int from bf_fn where prosecdef and proconfig = array['search_path=""']), 9, 'all nine RPCs are security definer with an empty search_path');
select is((select count(*)::int from pg_proc p where p.pronamespace = 'public'::regnamespace
             and (p.proname ~ '^_folio_' or p.proname ~ '^fn_booking_(deposit_required|base_quote|folio_soft_guard|payment_rules|payment_bump|adjustments_append_only)$'
                  or p.proname = 'fn_refund_row_guard' or p.proname = '_booking_policy_v1')
             and (has_function_privilege('anon', p.oid, 'execute') or has_function_privilege('authenticated', p.oid, 'execute'))),
  0, 'no helper or trigger function can be called by a client');
select ok(not has_table_privilege('anon', 'public.app_settings', 'select') or not exists (select 1 from pg_policy where polrelid = 'public.app_settings'::regclass and polname = 'app_settings_booking_policy_closed_anon') is false,
  'app_settings carries the restrictive anon policy for booking_policy');
select is((select count(*)::int from pg_policy where polrelid = 'public.app_settings'::regclass and polname like 'app_settings\_booking\_policy\_closed\_%'), 5,
  'five restrictive policies close the booking_policy row');
select is((select count(*)::int from information_schema.columns where table_schema = 'public' and table_name = 'booking_payments'
             and column_name in ('direction', 'refund_of_payment_id', 'change_id')), 3, 'booking_payments gained direction, refund_of_payment_id and change_id');
select is((select count(*)::int from pg_trigger where tgrelid = 'public.booking_inquiries'::regclass
             and tgname in ('booking_deposit_required', 'booking_base_quote', 'booking_folio_soft_guard') and tgenabled = 'O'), 3, 'the three booking_inquiries triggers are enabled');

select has_column('public', 'booking_adjustments', 'is_extra', 'booking_adjustments has the generated is_extra column');
select is((select count(*)::int from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('_folio_floor_v1', '_folio_mark_v1', '_folio_ensure_base_v1')
             and p.prosecdef and p.proconfig = array['search_path=""']), 3, 'the floor, mark and ensure_base helpers are security definer with an empty search_path');
select ok(position('booking_adjustments' in (select p.prosrc from pg_proc p where p.oid = to_regprocedure('public.kpi_recompute_v1(uuid,date,date)'))) > 0
          and position('is_extra' in (select p.prosrc from pg_proc p where p.oid = to_regprocedure('public.kpi_recompute_v1(uuid,date,date)'))) > 0,
  'kpi_recompute_v1 leaves the extras out of the direct revenue');
select ok(position('p.direction = ''in'' and p.method is distinct from ''deposit''' in (select p.prosrc from pg_proc p where p.oid = to_regprocedure('public.staff_guest_ledger_v1(uuid,uuid,uuid)'))) > 0,
  'the guest ledger counts only real money in as payments');

-- 2. base-quote trigger on each creation path and backfill (10) --------------------------------------------------------------------------------------
insert into fr values ('recA', pg_temp.rec('bf-key-booking-A001', 700, '09990000201', 1000));
insert into fr values ('recB', pg_temp.rec('bf-key-booking-B001', 710, '09990000202', 4000));
insert into fr values ('recC', pg_temp.rec('bf-key-booking-C001', 720, '09990000203', 4000));
insert into fr values ('recD', pg_temp.rec('bf-key-booking-D001', 730, '09990000204', 1000));
insert into fr values ('recE', pg_temp.rec('bf-key-booking-E001', 740, '09990000205', 2000));
select is((select count(*)::int from public.booking_adjustments where booking_id = pg_temp.bid('bf-key-booking-A001') and kind = 'base_quote'), 1,
  'record_offline_booking_v1 writes one base_quote');
select is((select amount_delta from public.booking_adjustments where booking_id = pg_temp.bid('bf-key-booking-A001') and kind = 'base_quote'), 4000.00::numeric, 'the base quote is the booked total');
select is((select policy_clause from public.booking_adjustments where booking_id = pg_temp.bid('bf-key-booking-A001') and kind = 'base_quote'), 'policy:v1', 'the base quote names the policy version');
select is((select security_deposit_required from public.booking_inquiries where id = pg_temp.bid('bf-key-booking-A001')), 800.00::numeric, 'the deposit asked is set from the policy at insert');
insert into public.booking_inquiries(id, property_id, source, status, guest_name, guest_phone, checkin_date, checkout_date, pax, total_amount)
values ('ab2f0001-0000-4000-8000-000000000001', 'ab2f0000-0000-4000-8000-0000000000a1', 'direct', 'pending', 'Synthetic Direct Insert', '09990000211',
        pg_temp.today() + 800, pg_temp.today() + 802, 2, 3000);
select is((select amount_delta from public.booking_adjustments where booking_id = 'ab2f0001-0000-4000-8000-000000000001' and kind = 'base_quote'), 3000.00::numeric,
  'a plain insert of a direct booking with a total gets its base_quote');
insert into public.booking_inquiries(id, property_id, source, status, guest_name, guest_phone, checkin_date, checkout_date, pax)
values ('ab2f0001-0000-4000-8000-000000000002', 'ab2f0000-0000-4000-8000-0000000000a1', 'direct', 'pending', 'Synthetic No Total', '09990000212',
        pg_temp.today() + 810, pg_temp.today() + 812, 2);
select is((select count(*)::int from public.booking_adjustments where booking_id = 'ab2f0001-0000-4000-8000-000000000002'), 0, 'a direct booking with no total gets no line');
select throws_ok($$insert into public.booking_adjustments(property_id, booking_id, change_id, kind, amount_delta, reason, idempotency_key)
  values ('ab2f0000-0000-4000-8000-0000000000a1', pg_temp.bid('bf-key-booking-A001'), gen_random_uuid(), 'base_quote', 1, 'second base', 'bf-second-base-quote-key')$$,
  '23505', null, 'a second base_quote for one booking is refused');
select throws_ok($$update public.booking_adjustments set reason = 'edited line' where booking_id = pg_temp.bid('bf-key-booking-A001')$$,
  '55000', null, 'a line cannot be edited (append only)');
select throws_ok($$delete from public.booking_adjustments where booking_id = pg_temp.bid('bf-key-booking-A001')$$, '55000', null, 'a line cannot be deleted (append only)');
select is((select count(*)::int from public.booking_inquiries b where b.property_id = 'ab2f0000-0000-4000-8000-0000000000a1' and b.source = 'direct' and b.total_amount is not null
             and (select count(*) from public.booking_adjustments a where a.booking_id = b.id and a.kind = 'base_quote') <> 1), 0, 'I1: every direct booking with a total has exactly one base_quote');

-- 3. folio by role (12) -------------------------------------------------------------------------------------------------------------------------------
insert into fr values ('folA', pg_temp.fol(1, pg_temp.bid('bf-key-booking-A001')));
insert into fr values ('folA2', pg_temp.fol(2, pg_temp.bid('bf-key-booking-A001')));
insert into fr values ('folA3', pg_temp.fol(3, pg_temp.bid('bf-key-booking-A001')));
select is((select v ->> 'outcome' from fr where k = 'folA'), 'folio', 'the owner reads the folio');
select is((select v ->> 'kind' from fr where k = 'folA'), 'direct', 'a direct booking answers kind direct');
select is((select (v -> 'totals' ->> 'owed')::numeric from fr where k = 'folA'), 3000.00::numeric, 'owed is the total less what was received');
select is((select (v -> 'totals' ->> 'stay_total')::numeric from fr where k = 'folA'), 4000.00::numeric, 'stay_total is the base quote');
select is((select (v ->> 'money')::boolean from fr where k = 'folA2'), true, 'the admin sees the money');
select is((select v ->> 'outcome' from fr where k = 'folA3'), 'denied', 'a cleaner is denied');
select ok(not (select v ? 'totals' from fr where k = 'folA3'), 'a denied answer carries no money');
select ok((select (v -> 'booking') ? 'staying_count' and (v -> 'booking') ? 'staying_version' from fr where k = 'folA'), 'the folio booking carries staying_count and staying_version');
select is((select v -> 'booking' ->> 'uid' from fr where k = 'folA') in ('direct:' || pg_temp.bid('bf-key-booking-A001')::text, 'cascade-direct-' || pg_temp.bid('bf-key-booking-A001')::text), true,
  'the folio booking uid is the live calendar uid');
select is((select (pg_temp.fol(1, 'ab2f0001-0000-4000-8000-0000000000ff'::uuid)) ->> 'outcome'), 'not_found', 'an unknown booking is not_found');
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name)
values ('ab2f0000-0000-4000-8000-0000000000a1', 'bf-airbnb-stay@airbnb.com', 'airbnb', 'confirmed', pg_temp.today() + 900, pg_temp.today() + 903, 'Synthetic Airbnb');
select is((select (public.staff_booking_folio_v1('ab2f0000-0000-4000-8000-0000000000a1', null, 'bf-airbnb-stay@airbnb.com') ->> 'kind')), 'airbnb',
  'an Airbnb stay answers kind airbnb (read as owner of the session, gate bypassed by claims below)') ;
select is((select (pg_temp.fol(1, pg_temp.bid('bf-key-booking-A001')) -> 'can' ->> 'cancel')::boolean), true, 'a confirmed future booking can be cancelled');
-- a chain is the same guest id, or the same phone AND the same e-mail; a phone alone (a family, an agent) is not one. C001 is checked (A001 is extended below).
update public.booking_inquiries set guest_email = 'chain.guest@example.test' where id = pg_temp.bid('bf-key-booking-C001');
insert into public.booking_inquiries(id, property_id, source, status, guest_name, guest_phone, guest_email, checkin_date, checkout_date, pax, total_amount)
values ('ab2f0001-0000-4000-8000-000000000003', 'ab2f0000-0000-4000-8000-0000000000a1', 'direct', 'confirmed', 'Synthetic Chain Part', '09990000203', 'chain.guest@example.test',
        pg_temp.today() + 722, pg_temp.today() + 724, 2, 2000),
       ('ab2f0001-0000-4000-8000-000000000005', 'ab2f0000-0000-4000-8000-0000000000a1', 'direct', 'confirmed', 'Synthetic Phone Only', '09990000203', null,
        pg_temp.today() + 718, pg_temp.today() + 720, 2, 1000);
select is((pg_temp.fol(1, pg_temp.bid('bf-key-booking-C001')) -> 'booking' -> 'chain' ->> 'of'), '2',
  'a back-to-back booking with the same phone and e-mail is a chain of 2; one that shares only the phone is not part of it');
select is((select (pg_temp.fol(1, 'ab2f0001-0000-4000-8000-000000000001') ->> 'outcome')), 'folio', 'a pending booking has a folio');

-- 4. date change (26) ---------------------------------------------------------------------------------------------------------------------------------
-- extend A by one night with a typed price (no rate card in the fixture): quote, then commit, then replay
insert into fr values ('xq', pg_temp.chg(1, pg_temp.bid('bf-key-booking-A001'), pg_temp.today() + 700, pg_temp.today() + 703, false, null, null, 1500, null, 'guest asked for one more night', null));
select is((select v ->> 'outcome' from fr where k = 'xq'), 'quote', 'an extension quote answers quote');
select is((select (v -> 'change' ->> 'delta')::numeric from fr where k = 'xq'), 1500.00::numeric, 'the quote carries the typed price');
insert into fr values ('xc', pg_temp.chg(1, pg_temp.bid('bf-key-booking-A001'), pg_temp.today() + 700, pg_temp.today() + 703, true, pg_temp.ver(pg_temp.bid('bf-key-booking-A001')), 1500, 1500, null, 'guest asked for one more night', 'bf-extend-key-A0001'));
select is((select v ->> 'outcome' from fr where k = 'xc'), 'changed', 'an extension commits');
select is((select checkout_date from public.booking_inquiries where id = pg_temp.bid('bf-key-booking-A001')), pg_temp.today() + 703, 'the booking checkout moved');
select is((select total_amount from public.booking_inquiries where id = pg_temp.bid('bf-key-booking-A001')), 5500.00::numeric, 'total_amount follows booked_total');
select is((select gross_amount from public.transactions where booking_id = pg_temp.bid('bf-key-booking-A001') and source = 'direct_booking' and status <> 'void'), 5500.00::numeric,
  'I2: the stay income row follows stay_total');
select is((pg_temp.chg(1, pg_temp.bid('bf-key-booking-A001'), pg_temp.today() + 700, pg_temp.today() + 703, true, 0, 1500, 1500, null, 'guest asked for one more night', 'bf-extend-key-A0001') ->> 'already_processed'),
  'true', 'the same key replays the answer');
-- the one-tap undo (A1 item 3): the latest change, back to its own "before" dates
select is((pg_temp.chg(1, pg_temp.bid('bf-key-booking-A001'), pg_temp.today() + 700, pg_temp.today() + 702, false, null, null, null, null, null, null,
                       (select (v ->> 'change_id')::uuid from fr where k = 'xc')) -> 'change' ->> 'delta')::numeric, -1500.00::numeric, 'the undo quote is the exact opposite of the change');
select is((pg_temp.chg(1, pg_temp.bid('bf-key-booking-A001'), pg_temp.today() + 700, pg_temp.today() + 702, false, null, null, null, null, null, null,
                       (select (v ->> 'change_id')::uuid from fr where k = 'xc')) -> 'change' -> 'free_change' ->> 'state'), 'not_counted', 'an undo never uses up a free change');
insert into fr values ('ux', pg_temp.chg(1, pg_temp.bid('bf-key-booking-A001'), pg_temp.today() + 700, pg_temp.today() + 702, true, pg_temp.ver(pg_temp.bid('bf-key-booking-A001')),
  -1500, null, null, null, 'bf-undo-key-A000001', (select (v ->> 'change_id')::uuid from fr where k = 'xc')));
select is((select v ->> 'outcome' from fr where k = 'ux'), 'changed', 'the undo commits without a reason');
select is((select checkout_date from public.booking_inquiries where id = pg_temp.bid('bf-key-booking-A001')), pg_temp.today() + 702, 'the undo put the checkout back');
select is((select count(*)::int from public.booking_adjustments where booking_id = pg_temp.bid('bf-key-booking-A001') and kind = 'shorten' and reverses_id is not null
             and policy_clause = 'change_reverted'), 1, 'the undo line reverses the change line');
select is((pg_temp.chg(1, pg_temp.bid('bf-key-booking-A001'), pg_temp.today() + 700, pg_temp.today() + 703, false, null, null, null, null, null, null,
                       (select (v ->> 'change_id')::uuid from fr where k = 'xc')) ->> 'reason'), 'not_reversible', 'a change that was already undone cannot be undone again');
-- shorten D by one night
insert into fr values ('sc', pg_temp.chg(1, pg_temp.bid('bf-key-booking-D001'), pg_temp.today() + 730, pg_temp.today() + 731, false, null, null, null, null, null, null));
select is((select v ->> 'outcome' from fr where k = 'sc'), 'quote', 'a shorten quote answers quote');
select is((select (v -> 'change' ->> 'delta')::numeric from fr where k = 'sc'), -2000.00::numeric, 'a one-night shorten of a 2-night, 4000 stay releases exactly 2000 (whole-peso rounding up, no loss)');
insert into fr values ('sx', pg_temp.chg(1, pg_temp.bid('bf-key-booking-D001'), pg_temp.today() + 730, pg_temp.today() + 731, true, pg_temp.ver(pg_temp.bid('bf-key-booking-D001')),
  (select (v -> 'change' ->> 'delta')::numeric from fr where k = 'sc'), null, null, 'guest leaves a night early', 'bf-shorten-key-D0001'));
select is((select v ->> 'outcome' from fr where k = 'sx'), 'changed', 'a shorten commits');
select is((select count(*)::int from public.booking_adjustments where booking_id = pg_temp.bid('bf-key-booking-D001') and kind = 'shorten'), 1, 'the shorten wrote one line');
-- move B by 20 days (free change, whole stay)
insert into fr values ('mv', pg_temp.chg(1, pg_temp.bid('bf-key-booking-B001'), pg_temp.today() + 750, pg_temp.today() + 752, true, pg_temp.ver(pg_temp.bid('bf-key-booking-B001')), 0, null, null, 'guest picked new dates', 'bf-move-key-B00001'));
select is((select v ->> 'outcome' from fr where k = 'mv'), 'changed', 'a move commits');
select is((select policy_clause from public.booking_adjustments where booking_id = pg_temp.bid('bf-key-booking-B001') and kind = 'date_change'), 'free_change', 'the first move uses the free change');
select is((select checkin_date from public.booking_inquiries where id = pg_temp.bid('bf-key-booking-B001')), pg_temp.today() + 750, 'the booking moved');
-- the undo of a date move reports not_counted too (plan section 14 item 3), not the computed free/used/late label
select is((pg_temp.chg(1, pg_temp.bid('bf-key-booking-B001'), (select a.checkin_before from public.booking_adjustments a where a.booking_id = pg_temp.bid('bf-key-booking-B001') and a.kind = 'date_change'),
                       (select a.checkout_before from public.booking_adjustments a where a.booking_id = pg_temp.bid('bf-key-booking-B001') and a.kind = 'date_change'), false, null, null, null, null, null, null,
                       (select (v ->> 'change_id')::uuid from fr where k = 'mv')) -> 'change' -> 'free_change' ->> 'state'), 'not_counted', 'the undo of a date move is not_counted, not free');
-- own Airbnb block is ignored (the block carries the booking reference and reason direct)
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, block_reason, block_note, guest_name)
values ('ab2f0000-0000-4000-8000-0000000000a1', 'bf-own-block@airbnb.com', 'airbnb', 'blocked', pg_temp.today() + 760, pg_temp.today() + 762, 'direct',
        'DIRECT ' || upper(left(pg_temp.bid('bf-key-booking-C001')::text, 8)), 'Own block');
select is((pg_temp.chg(1, pg_temp.bid('bf-key-booking-C001'), pg_temp.today() + 760, pg_temp.today() + 762, false, null, null, null, null, null, null) ->> 'outcome'), 'quote',
  'an Airbnb block that is the booking own block is not a conflict');
-- each conflict reason
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name) values
  ('ab2f0000-0000-4000-8000-0000000000a1', 'bf-conf-airbnb@airbnb.com', 'airbnb', 'confirmed', pg_temp.today() + 1000, pg_temp.today() + 1003, 'Synthetic Airbnb 2'),
  ('ab2f0000-0000-4000-8000-0000000000a1', 'brownout:bf-synthetic-1', 'manual', 'blocked', pg_temp.today() + 1010, pg_temp.today() + 1012, 'Brownout'),
  ('ab2f0000-0000-4000-8000-0000000000a1', 'bf-manual-block-1', 'manual', 'blocked', pg_temp.today() + 1020, pg_temp.today() + 1022, 'Manual');
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, recon_status, block_reason, block_reason_source) values
  ('ab2f0000-0000-4000-8000-0000000000a1', 'bf-labelled@airbnb.com', 'airbnb', 'blocked', pg_temp.today() + 1030, pg_temp.today() + 1032, 'admin_block', 'owner_use', 'staff');
select is((pg_temp.chg(1, pg_temp.bid('bf-key-booking-C001'), pg_temp.today() + 1000, pg_temp.today() + 1002, false, null, null, null, null, null, null) ->> 'reason'), 'airbnb_stay', 'conflict: airbnb_stay');
select is((pg_temp.chg(1, pg_temp.bid('bf-key-booking-C001'), pg_temp.today() + 1010, pg_temp.today() + 1012, false, null, null, null, null, null, null) ->> 'reason'), 'brownout_hold', 'conflict: brownout_hold');
select is((pg_temp.chg(1, pg_temp.bid('bf-key-booking-C001'), pg_temp.today() + 1020, pg_temp.today() + 1022, false, null, null, null, null, null, null) ->> 'reason'), 'manual_block', 'conflict: manual_block');
select is((pg_temp.chg(1, pg_temp.bid('bf-key-booking-C001'), pg_temp.today() + 1030, pg_temp.today() + 1032, false, null, null, null, null, null, null) ->> 'reason'), 'labelled_block', 'conflict: labelled_block');
select is((pg_temp.chg(1, pg_temp.bid('bf-key-booking-C001'), pg_temp.today() + 740, pg_temp.today() + 742, false, null, null, null, null, null, null) ->> 'reason'), 'direct_booking', 'conflict: another confirmed direct booking (E001)');

insert into fr values ('recG', pg_temp.rec('bf-key-booking-G001', 770, '09990000209', 1000));
select is((pg_temp.chg(1, pg_temp.bid('bf-key-booking-G001'), pg_temp.today() + 770, pg_temp.today() + 900, false, null, null, 100, null, null, null) ->> 'reason'), 'max_nights', 'sanity: a stay above max_stay_nights is refused');
select is((pg_temp.chg(1, pg_temp.bid('bf-key-booking-G001'), pg_temp.today() + 771, pg_temp.today() + 774, false, null, null, null, null, null, null) ->> 'reason'), 'one_change_at_a_time', 'sanity: a move that also changes the length is refused');
select is((pg_temp.chg(1, 'ab2f0001-0000-4000-8000-000000000001', pg_temp.today() + 800, pg_temp.today() + 803, false, null, null, 100, null, null, null) ->> 'reason'), 'pending_move_only', 'a pending booking can only move');
select is((pg_temp.chg(1, pg_temp.bid('bf-key-booking-G001'), pg_temp.today() + 770, pg_temp.today() + 772, false, null, null, null, null, null, null) ->> 'outcome'), 'no_change', 'the same dates answer no_change');
select is((pg_temp.chg(1, pg_temp.bid('bf-key-booking-G001'), pg_temp.today() - 5, pg_temp.today() - 3, false, null, null, null, null, null, null) ->> 'outcome'), 'invalid_input', 'dates in the past are refused');
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name)
-- the other uid form (the stay row is cascade-direct-), on dates apart from the stay: calendar_events_direct_no_overlap refuses two live direct rows on the same nights, and the duplicate count ignores dates
values ('ab2f0000-0000-4000-8000-0000000000a1', 'direct:' || pg_temp.bid('bf-key-booking-G001')::text, 'direct', 'confirmed', pg_temp.today() + 790, pg_temp.today() + 792, 'Synthetic duplicate row');
select is((pg_temp.chg(1, pg_temp.bid('bf-key-booking-G001'), pg_temp.today() + 780, pg_temp.today() + 782, false, null, null, null, null, null, null) ->> 'outcome'), 'calendar_rows_duplicate', 'two live calendar uids stop the change');

-- 5. concurrency (6) ---------------------------------------------------------------------------------------------------------------------------------
select is((pg_temp.chg(1, pg_temp.bid('bf-key-booking-E001'), pg_temp.today() + 740, pg_temp.today() + 741, true, 999, 0, null, null, 'x stale test', 'bf-stale-ver-key-E001') ->> 'outcome'), 'stale', 'a stale version is refused');
select is((pg_temp.chg(1, pg_temp.bid('bf-key-booking-E001'), pg_temp.today() + 740, pg_temp.today() + 741, true, pg_temp.ver(pg_temp.bid('bf-key-booking-E001')), 12345, null, null, 'x stale test', 'bf-stale-amt-key-E001') ->> 'outcome'), 'stale', 'a stale amount is refused');
insert into fr values ('rp1', pg_temp.chg(1, pg_temp.bid('bf-key-booking-E001'), pg_temp.today() + 740, pg_temp.today() + 741, false, null, null, null, null, null, null));
insert into fr values ('rp2', pg_temp.chg(1, pg_temp.bid('bf-key-booking-E001'), pg_temp.today() + 740, pg_temp.today() + 741, true, pg_temp.ver(pg_temp.bid('bf-key-booking-E001')),
  (select (v -> 'change' ->> 'delta')::numeric from fr where k = 'rp1'), null, null, 'concurrency check', 'bf-replay-key-E00001'));
select is((select v ->> 'outcome' from fr where k = 'rp2'), 'changed', 'the first commit succeeds');
select is((pg_temp.chg(1, pg_temp.bid('bf-key-booking-E001'), pg_temp.today() + 740, pg_temp.today() + 741, true, 0, 0, null, null, 'concurrency check', 'bf-replay-key-E00001') ->> 'already_processed'), 'true', 'a replay of the same call answers already_processed');
select is((pg_temp.chg(1, pg_temp.bid('bf-key-booking-E001'), pg_temp.today() + 740, pg_temp.today() + 742, true, 0, 0, null, null, 'concurrency check', 'bf-replay-key-E00001') ->> 'outcome'), 'invalid_input', 'the same key with different dates is refused');

select is((pg_temp.can(1, pg_temp.bid('bf-key-booking-E001'), 'guest', true, 999, 0, null, null, 'bf-cancel-stale-E00001') ->> 'outcome'), 'stale', 'a cancel with a stale version is refused');

-- 6. cancel (20) -------------------------------------------------------------------------------------------------------------------------------------
-- free: B (moved to +750, paid 4000)
insert into fr values ('cq', pg_temp.can(1, pg_temp.bid('bf-key-booking-B001'), 'guest', false, null, null, null, null, null));
select is((select v -> 'cancel' ->> 'rule' from fr where k = 'cq'), 'free', 'far-out cancel is free');
select is((select (v -> 'cancel' ->> 'kept_stay')::numeric from fr where k = 'cq'), 0::numeric, 'free cancel keeps nothing');
select is((select (v -> 'cancel' ->> 'refund_due')::numeric from fr where k = 'cq'), 4000.00::numeric, 'free cancel refunds what was received');
insert into fr values ('cc', pg_temp.can(1, pg_temp.bid('bf-key-booking-B001'), 'guest', true, pg_temp.ver(pg_temp.bid('bf-key-booking-B001')), 0, null, null, 'bf-cancel-key-B000001'));
select is((select v ->> 'outcome' from fr where k = 'cc'), 'cancelled', 'the free cancel commits');
select is((select status from public.booking_inquiries where id = pg_temp.bid('bf-key-booking-B001')), 'cancelled', 'the booking is cancelled');
select is((select count(*)::int from public.booking_adjustments where booking_id = pg_temp.bid('bf-key-booking-B001') and kind = 'cancellation_release'), 1, 'one cancellation_release line is written');
select is((select count(*)::int from public.booking_adjustments where booking_id = pg_temp.bid('bf-key-booking-B001') and kind in ('cancellation_fee', 'no_show_fee')), 0, 'kept = 0 writes no fee line');
select is((select gross_amount from public.transactions where booking_id = pg_temp.bid('bf-key-booking-B001') and source = 'direct_booking' and status <> 'void'), 0::numeric,
  'the stay income row follows stay_total to 0 and stays confirmed');
-- late: a booking two days out
insert into fr values ('recL', pg_temp.rec('bf-key-booking-L001', 2, '09990000206', 1000));
insert into fr values ('lq', pg_temp.can(1, pg_temp.bid('bf-key-booking-L001'), 'guest', false, null, null, null, null, null));
select is((select v -> 'cancel' ->> 'rule' from fr where k = 'lq'), 'late', 'a close-in cancel is late');
select is((select (v -> 'cancel' ->> 'kept_stay')::numeric from fr where k = 'lq'), 1000.00::numeric, 'kept = the least of the paid amount and the late share (partly paid)');
-- override needs a note and a number
select is((pg_temp.can(1, pg_temp.bid('bf-key-booking-L001'), 'guest', true, pg_temp.ver(pg_temp.bid('bf-key-booking-L001')), 300, 300, null, 'bf-cancel-key-L000001') ->> 'outcome'), 'needs_reason', 'an override without a note is refused');
insert into fr values ('lc', pg_temp.can(1, pg_temp.bid('bf-key-booking-L001'), 'guest', true, pg_temp.ver(pg_temp.bid('bf-key-booking-L001')), 300, 300, 'owner allows a smaller keep', 'bf-cancel-key-L000002'));
select is((select v ->> 'outcome' from fr where k = 'lc'), 'cancelled', 'an override with a note commits');
select is((select amount_delta from public.booking_adjustments where booking_id = pg_temp.bid('bf-key-booking-L001') and kind = 'cancellation_fee'), 300.00::numeric, 'the override fee line is the typed amount');
-- host and calamity
insert into fr values ('recH', pg_temp.rec('bf-key-booking-H001', 3, '09990000207', 2000));
select is((pg_temp.can(1, pg_temp.bid('bf-key-booking-H001'), 'host', false, null, null, null, null, null) -> 'cancel' ->> 'kept_stay')::numeric, 0::numeric, 'a host cancel keeps nothing');
select is((pg_temp.can(1, pg_temp.bid('bf-key-booking-H001'), 'calamity', false, null, null, null, null, null) -> 'cancel' ->> 'kept_stay')::numeric, 0::numeric, 'a calamity cancel keeps nothing');
-- no-show: too early, then due (dates set back by a trigger-free update, as only the session owner can)
insert into fr values ('recN', pg_temp.rec('bf-key-booking-N001', 12, '09990000208', 1000));
select is((pg_temp.can(1, pg_temp.bid('bf-key-booking-N001'), 'no_show', false, null, null, null, null, null) ->> 'reason'), 'no_show_too_early', 'no-show before the cut-off is refused');
insert into public.booking_inquiries(id, property_id, source, status, guest_name, guest_phone, checkin_date, checkout_date, pax, total_amount)
values ('ab2f0001-0000-4000-8000-000000000004', 'ab2f0000-0000-4000-8000-0000000000a1', 'direct', 'confirmed', 'Synthetic Past Stay', '09990000214',
        pg_temp.today() - 3, pg_temp.today() - 1, 2, 1000);
select is((pg_temp.can(1, 'ab2f0001-0000-4000-8000-000000000004', 'no_show', false, null, null, null, null, null) -> 'cancel' ->> 'rule'), 'no_show', 'no-show after the cut-off is quoted');
-- write order: release before fee, income row last
select ok((select min(created_at) from public.booking_adjustments where booking_id = pg_temp.bid('bf-key-booking-L001') and kind = 'cancellation_release')
        <= (select min(created_at) from public.booking_adjustments where booking_id = pg_temp.bid('bf-key-booking-L001') and kind = 'cancellation_fee'), 'the release line is written before the fee line');

select is((pg_temp.can(1, pg_temp.bid('bf-key-booking-B001'), 'guest', true, 0, 0, null, null, 'bf-cancel-key-B000001') ->> 'already_processed'), 'true', 'a cancel replay answers already_processed');
select is((pg_temp.can(1, pg_temp.bid('bf-key-booking-B001'), 'calamity', true, 0, 0, null, null, 'bf-cancel-key-B000001') ->> 'outcome'), 'invalid_input', 'the same cancel key with another reason is refused');
insert into fr values ('pol10', pg_temp.pol(1, 'free_cancel_days', '10'::jsonb));
insert into fr values ('recR', pg_temp.rec('bf-key-booking-R001', 8, '09990000210', 1000));
select is((pg_temp.can(1, pg_temp.bid('bf-key-booking-R001'), 'guest', false, null, null, null, null, null) -> 'cancel' ->> 'rule'), 'grace', 'a cancel soon after confirming, a week or more out, is within grace');
insert into fr values ('pol5', pg_temp.pol(1, 'free_cancel_days', '5'::jsonb));
select is((pg_temp.pol(2, 'free_cancel_days', '7'::jsonb) ->> 'outcome'), 'denied', 'an admin cannot change the policy (owner only)');
-- an override above what was received: the owner may, an admin is held to what was received
select is((pg_temp.can(2, pg_temp.bid('bf-key-booking-R001'), 'guest', false, null, null, 3000, null, null) -> 'cancel' ->> 'kept_stay')::numeric, 1000.00::numeric,
  'an admin override keeps at most what was received');
select is((pg_temp.can(1, pg_temp.bid('bf-key-booking-R001'), 'guest', false, null, null, 3000, null, null) -> 'cancel' ->> 'kept_stay')::numeric, 3000.00::numeric,
  'the owner may keep more than was received (up to the stay)');

-- 7. reopen (6) --------------------------------------------------------------------------------------------------------------------------------------
select is((pg_temp.reo(1, pg_temp.bid('bf-key-booking-B001'), pg_temp.ver(pg_temp.bid('bf-key-booking-B001')), 'guest changed their mind', 'bf-reopen-key-B00001') ->> 'outcome'), 'reopened', 'a sheet cancel is reopened within the window');
select is((select status from public.booking_inquiries where id = pg_temp.bid('bf-key-booking-B001')), 'confirmed', 'the booking is confirmed again');
select is(pg_temp.mny(pg_temp.bid('bf-key-booking-B001'), 'stay_total'), 4000.00::numeric, 'the reversing lines bring the stay total back');
select is((pg_temp.reo(1, pg_temp.bid('bf-key-booking-B001'), pg_temp.ver(pg_temp.bid('bf-key-booking-B001')), 'not cancelled anymore', 'bf-reopen-key-B00002') ->> 'outcome'), 'invalid_state', 'a booking that is not cancelled cannot be reopened');
select is((pg_temp.reo(2, pg_temp.bid('bf-key-booking-L001'), 0, 'old numbers on the sheet', 'bf-reopen-key-L00001') ->> 'outcome'), 'stale', 'a reopen on old numbers is stale');
-- a cancelled request (pending before) is not brought back as a confirmed stay
select is((pg_temp.can(1, 'ab2f0001-0000-4000-8000-000000000001', 'guest', true, pg_temp.ver('ab2f0001-0000-4000-8000-000000000001'), 0, null, null, 'bf-cancel-key-P000001') ->> 'outcome'), 'cancelled',
  'a pending request is cancelled');
select is((pg_temp.reo(1, 'ab2f0001-0000-4000-8000-000000000001', pg_temp.ver('ab2f0001-0000-4000-8000-000000000001'), 'try to bring it back', 'bf-reopen-key-P00001') -> 'reason') #>> '{}', 'not_reopenable',
  'a cancelled pending request cannot be reopened');
select is((pg_temp.fol(1, 'ab2f0001-0000-4000-8000-000000000001') -> 'can' ->> 'reopen')::boolean, false, 'the folio does not offer reopen for a cancelled pending request');
select is((pg_temp.reo(3, pg_temp.bid('bf-key-booking-B001'), 0, 'cleaner tries', 'bf-reopen-key-B00003') ->> 'outcome'), 'denied', 'a cleaner cannot reopen');
-- a host cancel waives the extras; reopening puts them back
insert into fr values ('recX', pg_temp.rec('bf-key-booking-X001', 20, '09990000213', 2000));
select is((pg_temp.cha(1, pg_temp.bid('bf-key-booking-X001'), 'fee_other', 100, null, null, 'extra towels', 'guest', null, pg_temp.ver(pg_temp.bid('bf-key-booking-X001')), 'bf-charge-key-X00001') ->> 'outcome'), 'added',
  'a fee is added to the booking that is cancelled next');
insert into fr values ('xhq', pg_temp.can(1, pg_temp.bid('bf-key-booking-X001'), 'host', false, null, null, null, null, null));
select is((select (v -> 'cancel' ->> 'extras_due')::numeric from fr where k = 'xhq'), 0::numeric, 'a host cancel holds no extras');
select is((select (v -> 'cancel' ->> 'refund_due')::numeric from fr where k = 'xhq'), 2000.00::numeric, 'a host cancel refunds everything received');
insert into fr values ('xhc', pg_temp.can(1, pg_temp.bid('bf-key-booking-X001'), 'host', true, pg_temp.ver(pg_temp.bid('bf-key-booking-X001')), 0, null, null, 'bf-cancel-key-X000001'));
select is((select v ->> 'outcome' from fr where k = 'xhc'), 'cancelled', 'the host cancel commits');
select is(pg_temp.mny(pg_temp.bid('bf-key-booking-X001'), 'extras_total'), 0::numeric, 'I2: the extras are waived with the stay');
select is((select gross_amount from public.transactions where external_ref = pg_temp.bid('bf-key-booking-X001')::text || ':fee'), 0::numeric, 'I2: the :fee income row follows the extras to 0');
select is((pg_temp.reo(1, pg_temp.bid('bf-key-booking-X001'), pg_temp.ver(pg_temp.bid('bf-key-booking-X001')), 'host changed their mind', 'bf-reopen-key-X00001') ->> 'outcome'), 'reopened', 'the host cancel is reopened');
select is(pg_temp.mny(pg_temp.bid('bf-key-booking-X001'), 'extras_total'), 100.00::numeric, 'reopening brings the extras back');
select is((select gross_amount from public.transactions where external_ref = pg_temp.bid('bf-key-booking-X001')::text || ':fee'), 100.00::numeric, 'I2: the :fee income row is back at 100');

-- a host cancel never waives damage: the fee line is waived, the damage line stays due and is not refunded
insert into fr values ('recY', pg_temp.rec('bf-key-booking-Y001', 25, '09990000214', 2000));
insert into public.inventory_damage_reports(id, property_id, rows, reason, photo_path, booking_id, source)
values ('ab2f0000-0000-4000-8000-0000000000d1', 'ab2f0000-0000-4000-8000-0000000000a1', '[]'::jsonb, 'broken', 'synthetic/damage-y001.jpg', pg_temp.bid('bf-key-booking-Y001'), 'turnover');
select is((pg_temp.cha(1, pg_temp.bid('bf-key-booking-Y001'), 'fee_other', 100, null, null, 'extra towels', 'guest', null, pg_temp.ver(pg_temp.bid('bf-key-booking-Y001')), 'bf-charge-key-Y00001') ->> 'outcome'), 'added',
  'a fee is added to the booking that gets a damage line and a host cancel');
select is((pg_temp.cha(1, pg_temp.bid('bf-key-booking-Y001'), 'damage_charge', 300, null, null, 'broken lamp', 'guest', 'ab2f0000-0000-4000-8000-0000000000d1', pg_temp.ver(pg_temp.bid('bf-key-booking-Y001')), 'bf-charge-key-Y00002') ->> 'outcome'), 'added',
  'a damage charge with a photo report is added');
insert into fr values ('yhq', pg_temp.can(1, pg_temp.bid('bf-key-booking-Y001'), 'host', false, null, null, null, null, null));
select is((select (v -> 'cancel' ->> 'extras_due')::numeric from fr where k = 'yhq'), 300.00::numeric, 'a host cancel holds the damage as due (the fee is waived)');
select is((select (v -> 'cancel' ->> 'refund_due')::numeric from fr where k = 'yhq'), 1700.00::numeric, 'a host cancel refunds received minus the damage');
insert into fr values ('yhc', pg_temp.can(1, pg_temp.bid('bf-key-booking-Y001'), 'host', true, pg_temp.ver(pg_temp.bid('bf-key-booking-Y001')), 0, null, null, 'bf-cancel-key-Y000001'));
select is((select v ->> 'outcome' from fr where k = 'yhc'), 'cancelled', 'the host cancel with a damage line commits');
select is((select gross_amount from public.transactions where external_ref = pg_temp.bid('bf-key-booking-Y001')::text || ':fee'), 0::numeric, 'the :fee income row is waived to 0');
select is((select gross_amount from public.transactions where external_ref = pg_temp.bid('bf-key-booking-Y001')::text || ':damage'), 300.00::numeric, 'the :damage income row is unchanged');
select is((select a.amount_delta from public.booking_adjustments a where a.booking_id = pg_temp.bid('bf-key-booking-Y001') and a.kind = 'discount' and a.policy_clause = 'fee_waiver'), -100.00::numeric,
  'the waiver line is the fee only, not the damage');
select is(pg_temp.mny(pg_temp.bid('bf-key-booking-Y001'), 'extras_total'), 300.00::numeric, 'the extras left after the cancel are the damage');
select is((pg_temp.reo(1, pg_temp.bid('bf-key-booking-Y001'), pg_temp.ver(pg_temp.bid('bf-key-booking-Y001')), 'host changed their mind', 'bf-reopen-key-Y00001') ->> 'outcome'), 'reopened', 'the host cancel with damage is reopened');
select is(pg_temp.mny(pg_temp.bid('bf-key-booking-Y001'), 'extras_total'), 400.00::numeric, 'reopening restores exactly what was waived (fee 100 plus damage 300)');
select is((select gross_amount from public.transactions where external_ref = pg_temp.bid('bf-key-booking-Y001')::text || ':fee'), 100.00::numeric, 'the :fee income row is back at 100 and the :damage row stays 300');

-- 8. charges (14) ------------------------------------------------------------------------------------------------------------------------------------
insert into fr values ('fee', pg_temp.cha(1, pg_temp.bid('bf-key-booking-A001'), 'fee_other', 200, null, null, 'extra towels', 'guest', null, pg_temp.ver(pg_temp.bid('bf-key-booking-A001')), 'bf-charge-key-A00001'));
select is((select v ->> 'outcome' from fr where k = 'fee'), 'added', 'a fee is added');
select ok((select (v ->> 'adjustment_id') is not null from fr where k = 'fee'), 'a charge answers the id of the line it wrote');
select is((pg_temp.cha(1, pg_temp.bid('bf-key-booking-A001'), 'fee_other', 999, null, null, 'extra towels', 'guest', null, 0, 'bf-charge-key-A00001') ->> 'outcome'), 'invalid_input',
  'the same charge key with another amount is refused');
select is(pg_temp.mny(pg_temp.bid('bf-key-booking-A001'), 'extras_total'), 200.00::numeric, 'extras_total counts the fee');
select is((select gross_amount from public.transactions where external_ref = pg_temp.bid('bf-key-booking-A001')::text || ':fee'), 200.00::numeric, 'I2: the :fee income row equals the extras');
select is((select source from public.transactions where external_ref = pg_temp.bid('bf-key-booking-A001')::text || ':fee'), 'booking_adjustment', 'the fee row has source booking_adjustment');
select is((pg_temp.cha(1, pg_temp.bid('bf-key-booking-A001'), 'fee_early_checkin', null, 2, 0, 'early arrival', 'guest', null, pg_temp.ver(pg_temp.bid('bf-key-booking-A001')), 'bf-charge-key-A00002') ->> 'outcome'), 'added', 'an hourly fee is added');
select ok((select count(*) from public.booking_adjustments where booking_id = pg_temp.bid('bf-key-booking-A001') and kind = 'fee_early_checkin') = 1, 'the hourly fee wrote its line');
select is((pg_temp.cha(1, pg_temp.bid('bf-key-booking-A001'), 'damage_charge', 500, null, null, 'broken lamp', 'guest', null, pg_temp.ver(pg_temp.bid('bf-key-booking-A001')), 'bf-charge-key-A00003') ->> 'outcome'), 'photo_required', 'a damage charge needs a photo report');
select is((pg_temp.cha(1, pg_temp.bid('bf-key-booking-C001'), 'discount', 100, null, null, 'goodwill gesture', 'guest', null, pg_temp.ver(pg_temp.bid('bf-key-booking-C001')), 'bf-charge-key-C00001') ->> 'outcome'), 'added', 'the owner adds a discount');
select is((pg_temp.cha(2, pg_temp.bid('bf-key-booking-C001'), 'discount', 3000, null, null, 'too generous', 'guest', null, pg_temp.ver(pg_temp.bid('bf-key-booking-C001')), 'bf-charge-key-C00002') ->> 'outcome'), 'over_limit', 'an admin discount above the limit is refused');
select is((pg_temp.cha(2, pg_temp.bid('bf-key-booking-C001'), 'discount', 100, null, null, 'small gesture', 'guest', null, pg_temp.ver(pg_temp.bid('bf-key-booking-C001')), 'bf-charge-key-C00003') ->> 'outcome'), 'added', 'an admin discount inside the limit is added');
select is((pg_temp.cha(3, pg_temp.bid('bf-key-booking-C001'), 'fee_other', 50, null, null, 'cleaner fee try', 'guest', null, pg_temp.ver(pg_temp.bid('bf-key-booking-C001')), 'bf-charge-key-C00004') ->> 'outcome'), 'denied', 'a cleaner cannot add a charge');
insert into fr values ('rv', pg_temp.chr(1, (select id from public.booking_adjustments where booking_id = pg_temp.bid('bf-key-booking-A001') and kind = 'fee_other'), 'added by mistake', 'bf-reverse-key-A00001'));
select is((select v ->> 'outcome' from fr where k = 'rv'), 'reversed', 'a charge is reversed');
select ok((select (v ->> 'adjustment_id') is not null from fr where k = 'rv'), 'a reversal answers the id of the reversing line');
select is(pg_temp.mny(pg_temp.bid('bf-key-booking-A001'), 'extras_total'), (select coalesce(sum(amount_delta), 0) from public.booking_adjustments where booking_id = pg_temp.bid('bf-key-booking-A001') and kind = 'fee_early_checkin'), 'the reversal takes the fee out of the extras');
select is((pg_temp.chr(1, (select id from public.booking_adjustments where booking_id = pg_temp.bid('bf-key-booking-A001') and kind = 'fee_other' and reverses_id is null), 'again', 'bf-reverse-key-A00002') ->> 'reason'), 'already_reversed', 'a line cannot be reversed twice');
select is((pg_temp.cha(1, 'ab2f0001-0000-4000-8000-000000000002', 'discount', 100, null, null, 'goodwill gesture', 'guest', null, pg_temp.ver('ab2f0001-0000-4000-8000-000000000002'), 'bf-charge-key-U00001') ->> 'reason'), 'total_unknown',
  'a booking with no total and no lines refuses a charge');

-- 9. refunds and deposit (8) -------------------------------------------------------------------------------------------------------------------------
select is((pg_temp.rfd(1, pg_temp.bid('bf-key-booking-C001'), 'refund', 99999, 'gcash_qr', 'SYNREFUND001', null, 'bf-refund-key-C00001') ->> 'outcome'), 'over_credit', 'a refund above the credit is refused');
select is((pg_temp.rfd(1, pg_temp.bid('bf-key-booking-A001'), 'refund', 100, 'gcash_qr', 'SYNREFUND002', null, 'bf-refund-key-A00001') ->> 'outcome'), 'over_credit', 'a refund while money is still owed (no credit) is refused');
select is((pg_temp.rfd(1, pg_temp.bid('bf-key-booking-A001'), 'deposit_return', 100, 'gcash_qr', 'SYNREFUND003', null, 'bf-refund-key-A00002') ->> 'outcome'), 'over_deposit', 'a deposit return without a held deposit is refused');
select is((pg_temp.rfd(3, pg_temp.bid('bf-key-booking-C001'), 'refund', 10, 'gcash_qr', 'SYNREFUND004', null, 'bf-refund-key-C00002') ->> 'outcome'), 'denied', 'a cleaner cannot record a refund');
insert into fr values ('dp', pg_temp.pay(pg_temp.bid('bf-key-booking-E001'), 800, 'bf-deposit-key-E00001', 'security_deposit'));
select is(pg_temp.mny(pg_temp.bid('bf-key-booking-E001'), 'deposit_held'), 800.00::numeric, 'a deposit payment is held');
select is((pg_temp.dep(1, pg_temp.bid('bf-key-booking-E001'), 100, pg_temp.ver(pg_temp.bid('bf-key-booking-E001')), 'bf-depapply-key-E0001') ->> 'outcome'), 'nothing_owed', 'E001 is paid in full after the shorten: nothing is taken from the deposit');
select is((select count(*)::int from public.booking_payments where booking_id = pg_temp.bid('bf-key-booking-E001') and direction = 'out' and kind = 'deposit_applied'), 0, 'nothing owed writes no deposit_applied row');
-- D001 (shortened, 1000 still owed) takes 500 from a deposit of 800
insert into fr values ('dpD', pg_temp.pay(pg_temp.bid('bf-key-booking-D001'), 800, 'bf-deposit-key-D00001', 'security_deposit'));
select is((pg_temp.dep(1, pg_temp.bid('bf-key-booking-D001'), 500, pg_temp.ver(pg_temp.bid('bf-key-booking-D001')), 'bf-depapply-key-D0001') ->> 'outcome'), 'applied', 'the deposit pays 500 of what is owed');
select is(pg_temp.mny(pg_temp.bid('bf-key-booking-D001'), 'deposit_held'), 300.00::numeric, 'the deposit held falls by the amount applied');
select is(pg_temp.mny(pg_temp.bid('bf-key-booking-D001'), 'owed'), 500.00::numeric, 'owed falls by the amount applied');
select throws_ok($$update public.booking_payments set direction = 'out' where booking_id = pg_temp.bid('bf-key-booking-E001') and kind = 'security_deposit'$$, '23514', null, 'an in/security_deposit row cannot become an out row');

-- 10. soft guard and /refund guard (4) -----------------------------------------------------------------------------------------------------------------
update public.booking_inquiries set status = 'cancelled' where id = pg_temp.bid('bf-key-booking-C001');
select is((select count(*)::int from public.booking_adjustments where booking_id = pg_temp.bid('bf-key-booking-C001') and policy_clause = 'outside_sheet'), 1, 'a cancel outside the sheet writes its own release line');
update public.booking_inquiries set checkin_date = checkin_date + 1, checkout_date = checkout_date + 1 where id = pg_temp.bid('bf-key-booking-E001');
select is((select count(*)::int from public.follow_up_tasks where source_kind = 'booking_folio' and starts_with(source_ref, pg_temp.bid('bf-key-booking-E001')::text || ':edit:')), 1,
  'a date change outside the sheet is tolerated and opens one task');
select throws_ok($$insert into public.transactions(property_id, txn_type, category, source, status, transaction_date, gross_amount, currency, booking_id, external_ref)
  values ('ab2f0000-0000-4000-8000-0000000000a1', 'expense', 'refund', 'refund', 'confirmed', current_date, 10, 'PHP', pg_temp.bid('bf-key-booking-A001'), 'bf-refund-guard')$$,
  '55000', null, '/refund is refused for a booking managed in Edit booking');
select is((select count(*)::int from public.transactions where external_ref = 'bf-refund-guard'), 0, 'the refused refund row left nothing behind');

select * from finish();
rollback;
