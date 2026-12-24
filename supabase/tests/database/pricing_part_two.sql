-- pricing_part_two (20270205000000): promotions, tier discounts, Automatic prices, the owner's yes, what is sent back, and the loss-warning costs.
-- Made-up bookings; everything rolls back. The peso figures are the ones on the approved rule page.
begin;
select plan(114);

grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;
grant execute on function public.current_staff_authorized(text, uuid) to authenticated, service_role;
create function pg_temp.as_user(p_uid uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated', 'aal', 'aal1', 'iat', extract(epoch from now())::bigint - 60)::text, true),
         set_config('role', 'authenticated', true);
$$;
create function pg_temp.try(p text) returns jsonb language plpgsql as $f$
declare r jsonb;
begin execute p into r; return coalesce(r, 'null'::jsonb);
exception when others then return jsonb_build_object('err', sqlstate); end $f$;
create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('e5000600-0000-4000-8000-0000000000' || p)::uuid $$;
-- the Monday 200 days out, so the weekdays are the same whenever this runs
create function pg_temp.d(n int) returns date language sql stable as $$ select date_trunc('week', (now() at time zone 'Asia/Manila')::date + 206)::date + n $$;
create function pg_temp.h() returns uuid language sql immutable as $$ select '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'::uuid $$;
grant execute on function pg_temp.as_user(uuid), pg_temp.try(text), pg_temp.id(text), pg_temp.d(int), pg_temp.h() to public;
create temp table _t(k text primary key, v jsonb);
grant all on _t to public;

insert into public.properties(id, name, is_active) values (pg_temp.h(), 'Zz Pricing House', true) on conflict (id) do nothing;
insert into public.properties(id, name, is_active) values (pg_temp.id('99'), 'Zz Other House', true);
insert into auth.users(id, email) select pg_temp.id(u), 'zz-p2-' || u || '@example.com' from unnest(array['01', '02', '03', '04']) u;
insert into public.staff_access_profiles(user_id, role) values (pg_temp.id('01'), 'owner'), (pg_temp.id('02'), 'admin'), (pg_temp.id('03'), 'cleaner'), (pg_temp.id('04'), 'finance');
insert into public.staff_property_access(user_id, property_id) select pg_temp.id(u), pg_temp.h() from unnest(array['01', '02', '03', '04']) u;
delete from public.booking_rate_policy_versions where property_id = pg_temp.h();
delete from public.rate_promotions where property_id = pg_temp.h();
insert into public.booking_rate_policy_versions(property_id, effective_from, nightly_rate, currency, terms, approved_by, idempotency_key) values (pg_temp.h(), current_date - 30, 1780, 'PHP',
  '{"deposit_pct":100,"tiers":[{"min_nights":2,"pct":5},{"min_nights":5,"pct":10},{"min_nights":7,"pct":15},{"min_nights":14,"pct":20},{"min_nights":28,"pct":25}]}', pg_temp.id('01'), 'zz-p2-card-000000001');
insert into public.guests(id, property_id, name, tier, total_stays) values (pg_temp.id('a1'), pg_temp.h(), 'Zz Vip', 'vip', 8), (pg_temp.id('a2'), pg_temp.h(), 'Zz Regular', 'regular', 4), (pg_temp.id('a3'), pg_temp.h(), 'Zz Returning', 'returning', 2),
  (pg_temp.id('a4'), pg_temp.h(), 'Zz New', null, 0);
create function pg_temp.ex(ci int, n int, t text) returns text language sql stable as $$ -- 'by itself|asks'
  select coalesce(x #>> '{auto,amount}', '-') || '|' || coalesce(x #>> '{ask,amount}', '-') from (select public._pricing_extras_v1(pg_temp.h(), pg_temp.d(ci), pg_temp.d(ci + n), t) x) y $$;
create function pg_temp.sum(ci int, n int) returns numeric language sql stable as $$ select sum(rate) from public._pricing_stay_nights_v1(pg_temp.h(), pg_temp.d(ci), pg_temp.d(ci + n)) $$;

-- 1. closed doors
select ok(not exists (select 1 from unnest(array['pricing_settings', 'guest_offers', 'booking_discounts']) t, unnest(array['anon', 'authenticated', 'service_role']) r, unnest(array['select', 'insert', 'update', 'delete']) p
  where has_table_privilege(r, 'public.' || t, p)), 'no app role touches the new tables directly');
select ok((select bool_and(relrowsecurity) from pg_class where oid in ('public.pricing_settings'::regclass, 'public.guest_offers'::regclass, 'public.booking_discounts'::regclass)), 'and row security is on');
select is((select string_agg(p.proname, ',' order by p.proname) from pg_proc p where p.pronamespace = 'public'::regnamespace and (p.proname ~ '^_?(pricing|guest_offer|booking_discount)' or p.proname like 'fn_booking_discount%') and has_function_privilege('anon', p.oid, 'execute')), null, 'a visitor can call none of the new functions');
select is((select string_agg(p.proname, ',' order by p.proname) from pg_proc p where p.pronamespace = 'public'::regnamespace and (p.proname ~ '^_?(pricing|guest_offer|booking_discount)' or p.proname like 'fn_booking_discount%') and has_function_privilege('service_role', p.oid, 'execute')), 'booking_discount_upfront_v1', 'the server role can call only Cassy''s one');
select ok((select bool_and(p.prosecdef and p.proconfig = array['search_path=""']) from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('pricing_settings_save_v1', 'guest_offer_save_v1', 'guest_offer_switch_v1', 'booking_discounts_v1', 'booking_discount_decide_v1', 'booking_discount_sent_v1', 'booking_discount_upfront_v1', 'pricing_desk_v1')), 'every one runs with an empty search path');
select pg_temp.as_user(pg_temp.id('03'));
insert into _t values ('c1', pg_temp.try($$select public.pricing_desk_v1()$$)), ('c2', pg_temp.try($$select public.booking_discounts_v1()$$)), ('c3', pg_temp.try($$select public.pricing_settings_save_v1('{"lo":1}', 'test')$$)),
  ('c4', pg_temp.try($$select public.guest_offer_save_v1('{"name":"Zz cleaner","kind":"pct","amount":10}')$$));
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('f1', pg_temp.try($$select public.pricing_desk_v1()$$)), ('f2', pg_temp.try($$select public.pricing_settings_save_v1('{"lo":1}', 'test')$$));
reset role;
select is((select v ->> 'outcome' from _t where k = 'c1'), 'denied', 'a cleaner reads no prices desk');
select is((select v ->> 'outcome' from _t where k = 'c2'), 'denied', 'nor the discounts');
select is((select v ->> 'err' from _t where k = 'c3'), '42501', 'nor changes a setting');
select is((select v ->> 'err' from _t where k = 'c4'), '42501', 'nor starts a promotion');
select ok((select (v ->> 'ok')::boolean and v -> 'offers' = 'null'::jsonb and v -> 'discounts' = 'null'::jsonb from _t where k = 'f1'), 'finance reads the settings and costs, and no guest');
select is((select v ->> 'err' from _t where k = 'f2'), '42501', 'finance changes nothing');

-- 2. the price before any extra: the same pesos as the site
select is(array[pg_temp.sum(0, 1), pg_temp.sum(0, 2), pg_temp.sum(0, 3), pg_temp.sum(0, 5), pg_temp.sum(0, 7), pg_temp.sum(0, 14)], array[1780, 3382, 5073, 8010, 10591, 19936]::numeric[], '1, 2, 3, 5, 7 and 14 nights with the nights discount');

-- 3. the tiers
select is(pg_temp.ex(0, 2, null), '-|-', 'a new guest: the standard price');
select is(pg_temp.ex(0, 2, 'returning'), '-|-', 'Returning: the standard price and the nights discount only');
select is(pg_temp.ex(0, 2, 'regular'), '-|102', 'Regular 3% on 2 nights is 102 and asks first');
select is(pg_temp.ex(0, 3, 'regular'), '-|153', 'on 3 nights 153');
select is(pg_temp.ex(0, 2, 'vip'), '170|-', 'VIP 5% on 2 nights is 170, by itself');
select is(pg_temp.ex(0, 3, 'vip'), '255|-', 'on 3 nights 255');
select is(pg_temp.ex(0, 7, 'vip'), '532|-', 'on 7 nights 532');
select is(pg_temp.ex(0, 28, 'vip'), '-|-', '28 nights or more: the host arranges it');
insert into public.rate_promotions(id, property_id, name, first_night, last_night, nightly_rate, created_by) values (pg_temp.id('d1'), pg_temp.h(), 'Zz own price', pg_temp.d(21), pg_temp.d(22), 2100, pg_temp.id('01'));
select is(pg_temp.sum(21, 2) || ' ' || pg_temp.ex(21, 2, 'vip'), '4200 -|-', 'nights with their own price take no discount at all');
select is(pg_temp.sum(20, 2) || ' ' || pg_temp.ex(20, 2, 'vip'), '3791 85|-', 'a mixed stay: only the other night does');

-- 4. promotions
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('o1', public.guest_offer_save_v1(jsonb_build_object('name', 'Zz ten off', 'kind', 'pct', 'amount', 10, 'first_night', pg_temp.d(0), 'last_night', pg_temp.d(6)))),
  ('o2', public.guest_offer_save_v1(jsonb_build_object('name', 'Stay 7, pay 6', 'kind', 'free', 'stay_nights', 7, 'pay_nights', 6, 'first_night', pg_temp.d(28), 'last_night', pg_temp.d(41)))),
  ('o3', public.guest_offer_save_v1(jsonb_build_object('name', 'Zz two hundred', 'kind', 'php', 'amount', 200, 'first_night', pg_temp.d(49), 'last_night', pg_temp.d(55), 'weekdays', '[1,4]'::jsonb, 'tell_guests', false))),
  ('o4', public.guest_offer_save_v1(jsonb_build_object('name', 'Zz for Regulars', 'kind', 'pct', 'amount', 12, 'first_night', pg_temp.d(63), 'last_night', pg_temp.d(69), 'audience', 'regular', 'min_nights', 3))),
  ('bad1', public.guest_offer_save_v1(jsonb_build_object('name', 'Zz', 'kind', 'pct', 'amount', 10, 'first_night', pg_temp.d(0), 'last_night', pg_temp.d(6)))),
  ('bad2', public.guest_offer_save_v1(jsonb_build_object('name', 'Zz too much', 'kind', 'pct', 'amount', 95, 'first_night', pg_temp.d(0), 'last_night', pg_temp.d(6)))),
  ('bad3', public.guest_offer_save_v1(jsonb_build_object('name', 'Zz free of what', 'kind', 'free', 'stay_nights', 3, 'pay_nights', 3, 'first_night', pg_temp.d(0), 'last_night', pg_temp.d(6)))),
  ('bad4', public.guest_offer_save_v1(jsonb_build_object('name', 'Zz over already', 'kind', 'pct', 'amount', 5, 'first_night', '2026-01-01', 'last_night', '2026-01-05'))),
  ('bad5', public.guest_offer_save_v1(jsonb_build_object('name', 'Zz no dates', 'kind', 'pct', 'amount', 5))), ('bad6', public.guest_offer_save_v1(jsonb_build_object('name', 'Zz bad day', 'kind', 'pct', 'amount', 5, 'first_night', 'soon', 'last_night', pg_temp.d(6))));
reset role;
select ok((select bool_and((v ->> 'ok')::boolean) from _t where k like 'o_'), 'an admin starts four promotions');
select ok((select bool_and(not (v ->> 'ok')::boolean) from _t where k like 'bad_'), 'a short name, 95%, a free night that is not free, dates that are over, none or no date: all refused');
select is(pg_temp.ex(0, 3, null), '-|507', '10% off 3 nights is 507, and asks');
select is(pg_temp.ex(0, 3, 'regular'), '-|507', 'Regular beside it: only the bigger one, never both');
select is(pg_temp.ex(5, 3, null), '-|338', 'a stay that runs past the last night: only the nights inside');
select is(pg_temp.ex(28, 7, null), '-|1491', 'Stay 7, pay 6: 1,491, not 1,513, held at the lowest price');
select ok((select (public._pricing_extras_v1(pg_temp.h(), pg_temp.d(28), pg_temp.d(35), null) #>> '{ask,held}')::boolean), 'and it says it was held');
select is(pg_temp.ex(28, 6, null), '-|-', '6 nights earn no free night');
select is(pg_temp.ex(28, 7, 'vip'), '532|959', 'a VIP there: 532 by itself, the other 959 asks first, 1,491 in all');
select is(pg_temp.ex(49, 7, null), '-|400', '200 off on Mondays and Thursdays only');
select is(pg_temp.ex(63, 2, 'regular') || ' ' || pg_temp.ex(63, 3, 'regular') || ' ' || pg_temp.ex(63, 3, null), '-|102 -|609 -|-', 'for Regular guests from 3 nights: neither shorter stays nor others');

-- 5. what guests may be told
select is((select string_agg(o ->> 'name', ', ' order by o ->> 'name') from jsonb_array_elements(public.get_rate_card_v1(pg_temp.h()) -> 'offers') o), 'Stay 7, pay 6, Zz ten off', 'the card names the promotions everyone may hear of');
select ok((select bool_and(not o ? 'amount' and not o ? 'kind' and not o ? 'audience') from jsonb_array_elements(public.get_rate_card_v1(pg_temp.h()) -> 'offers') o), 'without an amount');
select is(position('vip' in lower((public.get_rate_card_v1(pg_temp.h()) - 'offers')::text)), 0, 'and the card says nothing about tiers');
select is(public.get_rate_card_v1(pg_temp.h()) -> 'fees', '{"late": 200, "early": 100, "deposit": 800}'::jsonb, 'the card carries the fees and the deposit');
select is(public.get_rate_card_v1(pg_temp.h()) -> 'auto', '{}'::jsonb, 'no automatic price while the mode is Suggest');
select is(public.get_rate_card_v1(pg_temp.id('99')), null, 'a house without a card still reads nothing');

-- 6. settings
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('s1', public.pricing_settings_save_v1('{"lo": 1500}', 'Lowest price')), ('s_bad1', public.pricing_settings_save_v1('{"lo": 2500}', 'over the highest')), ('s_bad2', public.pricing_settings_save_v1('{"nothing": 1}', 'unknown key')),
  ('s_bad3', public.pricing_settings_save_v1('{"tiers": {"vip": {"on": true, "pct": 5}}}', 'two tiers gone')), ('s_bad4', public.pricing_settings_save_v1('{"weekend": {"on": true, "pct": 10, "days": [9]}}', 'no such day')), ('s_bad5', public.pricing_settings_save_v1('{"mode": "full"}', 'no such mode')),
  ('s_bad6', public.pricing_settings_save_v1('{"holidays": [{"n": "Zz", "a": "13-40", "b": "01-01"}]}', 'no such date'));
reset role;
select ok((select (v ->> 'ok')::boolean from _t where k = 's1') and (select bool_and(not (v ->> 'ok')::boolean) from _t where k like 's_bad%'), 'an admin saves a limit; a wrong value, day, mode or date is refused');
select is((select value from public.pricing_settings where property_id = pg_temp.h()), '{"lo": 1500}'::jsonb, 'only what changed is stored');
select is(pg_temp.ex(28, 7, null), '-|91', 'with 1,500 as the lowest price the free night gives 91');
select is((select count(*)::int from public.booking_lifecycle_events where event_type in ('pricing_settings_saved', 'guest_offer_saved') and property_id = pg_temp.h()), 5, 'each saved change is in the history');
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('s2', public.pricing_settings_save_v1('{"lo": 1300, "discounts_on": false}', 'Everything off'));
reset role;
select is(pg_temp.ex(0, 3, 'vip') || ' ' || jsonb_array_length(public.get_rate_card_v1(pg_temp.h()) -> 'offers'), '-|- 0', 'the switch off: no tier, no promotion, and guests hear of none');
update public.pricing_settings set value = value || '{"discounts_on": true, "tier_max": 4}' where property_id = pg_temp.h();
select is(pg_temp.ex(14, 2, 'vip'), '136|-', 'the most a tier can get caps VIP at 4%');
update public.pricing_settings set value = value || '{"tier_max": 5, "auto_tiers": ["regular", "vip"]}' where property_id = pg_temp.h();
select is(pg_temp.ex(14, 2, 'regular'), '102|-', 'Regular applies by itself once the owner says so');
update public.pricing_settings set value = value || '{"auto_tiers": []}' where property_id = pg_temp.h();
select is(pg_temp.ex(14, 2, 'vip'), '-|170', 'and VIP asks when he says nobody');
update public.pricing_settings set value = value || '{"auto_tiers": ["vip"]}' where property_id = pg_temp.h();

-- 7. Automatic
update public.pricing_settings set value = value || '{"mode": "auto", "holiday": {"on": true, "pct": 15}, "weekend": {"on": true, "pct": 10, "days": [5, 6]}, "holidays": [{"n": "Zz fiesta", "k": ""}]}'::jsonb where property_id = pg_temp.h();
update public.pricing_settings set value = jsonb_set(value, '{holidays}', jsonb_build_array(jsonb_build_object('n', 'Zz fiesta', 'a', pg_temp.d(72), 'b', pg_temp.d(73)))) where property_id = pg_temp.h();
select is(public.pricing_auto_nights_v1(pg_temp.h(), pg_temp.d(70), pg_temp.d(76)), jsonb_build_object(to_char(pg_temp.d(72), 'YYYY-MM-DD'), 2050, to_char(pg_temp.d(73), 'YYYY-MM-DD'), 2050, to_char(pg_temp.d(74), 'YYYY-MM-DD'), 1960, to_char(pg_temp.d(75), 'YYYY-MM-DD'), 1960),
  'the holiday costs 2,050 and Friday and Saturday 1,960; the other nights keep the standard rate');
update public.pricing_settings set value = jsonb_set(jsonb_set(value, '{holiday,pct}', '0'), '{holidays,0,b}', to_jsonb(pg_temp.d(74)::text)) where property_id = pg_temp.h();
select is(public.pricing_auto_nights_v1(pg_temp.h(), pg_temp.d(74), pg_temp.d(74)) ->> to_char(pg_temp.d(74), 'YYYY-MM-DD'), '1960', 'a holiday with a smaller raise never makes a raised weekday cheaper');
update public.pricing_settings set value = jsonb_set(jsonb_set(value, '{holiday,pct}', '15'), '{holidays,0,b}', to_jsonb(pg_temp.d(73)::text)) where property_id = pg_temp.h();
select is(public.get_rate_card_v1(pg_temp.h()) -> 'auto' ->> to_char(pg_temp.d(74), 'YYYY-MM-DD'), '1960', 'the card carries it, so the site and Cassy charge it');
select is(pg_temp.sum(74, 2), 3724::numeric, 'the nights discount comes off an automatic price: 2 x 1,862');
select is(pg_temp.sum(21, 2), 4200::numeric, 'the owner''s own price wins');
select is(public._folio_night_price_v1(pg_temp.h(), pg_temp.d(74)) ->> 'price', '1960', 'an added night costs the automatic price');
select is(public._folio_night_price_v1(pg_temp.h(), pg_temp.d(21)) ->> 'source', 'promo', 'or the owner''s own');
update public.pricing_settings set value = value || '{"hi": 2000}' where property_id = pg_temp.h();
select is(public.pricing_auto_nights_v1(pg_temp.h(), pg_temp.d(72), pg_temp.d(72)) ->> to_char(pg_temp.d(72), 'YYYY-MM-DD'), '2000', 'never past the highest price');
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date) values (pg_temp.h(), 'zz-p2-beside', 'airbnb', 'confirmed', pg_temp.d(78), pg_temp.d(79));
update public.pricing_settings set value = value || '{"hi": 2400, "beside": {"on": true, "pct": 5}}' where property_id = pg_temp.h();
select is((select string_agg(key, ',' order by key) from jsonb_object_keys(public.pricing_auto_nights_v1(pg_temp.h(), pg_temp.d(76), pg_temp.d(80))) key), to_char(pg_temp.d(77), 'YYYY-MM-DD') || ',' || to_char(pg_temp.d(79), 'YYYY-MM-DD'), 'the nights beside a booking, when that rule is on');
select is(array[public._pricing_easter_v1(2027), public._pricing_easter_v1(2028), public._pricing_easter_v1(2030)], array['2027-03-28', '2028-04-16', '2030-04-21']::date[], 'Holy Week follows Easter');
select is(public._pricing_holiday_v1('[{"n":"Holy Week","k":"easter"},{"n":"New Year","a":"12-30","b":"01-01"}]', d::date), w, 'holiday ' || d) from (values ('2027-03-25', 'Holy Week'), ('2027-03-28', null), ('2027-12-31', 'New Year'), ('2028-01-01', 'New Year'), ('2028-01-02', null)) x(d, w);
delete from public.pricing_settings where property_id = pg_temp.h();

-- 8. bookings on the site: who asks, who gets it by himself
create function pg_temp.book(p text, g text, ci int, n int, ch text default 'site') returns void language plpgsql as $$ -- as submit-booking does: the request, then the guest it belongs to
begin
  insert into public.booking_inquiries(id, property_id, guest_name, guest_phone, checkin_date, checkout_date, pax, total_amount, deposit_amount, status, source, channel, notes)
  values (pg_temp.id(p), pg_temp.h(), 'Zz Guest ' || p, '+63 917 555 01' || right(p, 1) || '0', pg_temp.d(ci), pg_temp.d(ci + n), 2, pg_temp.sum(ci, n), pg_temp.sum(ci, n), 'pending', 'direct', ch, null);
  update public.booking_inquiries set guest_id = pg_temp.id(g) where id = pg_temp.id(p);
end $$;
select pg_temp.book('b1', 'a2', 14, 3); -- Regular
select pg_temp.book('b2', 'a1', 28, 7); -- VIP in the free night weeks
select pg_temp.book('b3', 'a3', 91, 2); -- Returning
select pg_temp.book('b4', 'a2', 98, 2, 'walk_in'); -- a price the host typed
select pg_temp.book('b5', 'a4', 0, 3); -- a new guest and a promotion
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('l1', public.booking_discounts_v1());
reset role;
select is((select string_agg(x ->> 'guest' || ' ' || (x ->> 'label') || ' ' || (x ->> 'amount')::numeric::int, '; ' order by x ->> 'guest') from _t, jsonb_array_elements(v -> 'waiting') x where k = 'l1'),
  'Zz Guest b1 Regular 3% 153; Zz Guest b2 Stay 7, pay 6 959; Zz Guest b5 Zz ten off 507', 'three wait for a yes');
select is((select x ->> 'label' || ' ' || (x ->> 'amount')::numeric::int from _t, jsonb_array_elements(v -> 'coming') x where k = 'l1'), 'VIP 5% 532', 'the VIP''s own goes by itself');
select is((select count(*)::int from public.booking_discounts where booking_id in (pg_temp.id('b3'), pg_temp.id('b4'))), 0, 'Returning and a typed price earn nothing');
select is((select sum(total_amount) from public.booking_inquiries where id in (pg_temp.id('b1'), pg_temp.id('b2'))), 15664.00, 'and no price has changed yet');
update public.booking_inquiries set checkout_date = checkout_date - 1 where id = pg_temp.id('b1');
select is((select amount::int from public.booking_discounts where booking_id = pg_temp.id('b1')), 102, 'a night less, and what waits follows');
update public.booking_inquiries set checkout_date = checkout_date + 1, total_amount = 5073 where id = pg_temp.id('b1');

-- 9. the yes, before and after the booking is confirmed
create temp table _e as select b, public.record_payment_evidence_candidate(b, 'receipt_ocr', 'receipt:zz-p2-' || k, repeat(k, 64), 'zz-p2-synthetic-receipt-' || k, 'ocr-v1', now(), a, 'PHP', 'ZZP2REF' || k, null, array['gcash_qr']) as e, a, k
  from (values (pg_temp.id('b1'), 5073, '1'), (pg_temp.id('b2'), 10591, '2'), (pg_temp.id('b5'), 5073, '5')) x(b, a, k);
alter table _e add column c uuid; update _e set c = public.compare_booking_payment_evidence(b, array[e]); grant select on _e to public;
select pg_temp.as_user(pg_temp.id('02'));
insert into _t select 'd1', public.booking_discount_decide_v1((x ->> 'id')::uuid, 'refund') from _t, jsonb_array_elements(v -> 'waiting') x where k = 'l1' and x ->> 'guest' = 'Zz Guest b1';
insert into _t select 'd1b', public.booking_discount_decide_v1((x ->> 'id')::uuid, 'no') from _t, jsonb_array_elements(v -> 'waiting') x where k = 'l1' and x ->> 'guest' = 'Zz Guest b1';
insert into _t select 'conf' || k, pg_temp.try(format('select public.staff_confirm_direct_booking_v1(%L, null, null, %s, null, %L, %L)', b, a, c, 'zz-p2-onetap-key-000' || k)) from _e;
insert into _t values ('l2', public.booking_discounts_v1());
reset role;
select is((select v ->> 'status' from _t where k = 'd1'), 'due', 'the admin says yes while the request still waits');
select is((select v ->> 'outcome' from _t where k = 'd1b'), 'already', 'the first answer counts');
select is((select string_agg(v ->> 'outcome', ',' order by k) from _t where k like 'conf_'), 'confirmed,confirmed,confirmed', 'the three bookings are confirmed for what the guests paid');
select is((select total_amount from public.booking_inquiries where id = pg_temp.id('b1')), 4920.00, 'confirmed: the Regular''s stay is 4,920');
select is((select public._folio_money_v1(pg_temp.id('b1')) ->> 'credit')::numeric, 153::numeric, 'and 153 is owed back');
select is((select string_agg(x ->> 'guest' || ' ' || (x ->> 'amount')::numeric::int, '; ' order by x ->> 'guest') from _t, jsonb_array_elements(v -> 'to_send') x where k = 'l2'), 'Zz Guest b1 153; Zz Guest b2 532', 'the list to send back holds both');
select is((select jsonb_array_length(v -> 'waiting') from _t where k = 'l2'), 2, 'two still wait');
select pg_temp.as_user(pg_temp.id('01'));
insert into _t select 'd2', public.booking_discount_decide_v1((x ->> 'id')::uuid, 'refund') from _t, jsonb_array_elements(v -> 'waiting') x where k = 'l2' and x ->> 'guest' = 'Zz Guest b2';
insert into _t select 'd5', public.booking_discount_decide_v1((x ->> 'id')::uuid, 'offer') from _t, jsonb_array_elements(v -> 'waiting') x where k = 'l2' and x ->> 'guest' = 'Zz Guest b5';
insert into _t values ('l3', public.booking_discounts_v1());
insert into _t select 'sent', public.booking_discount_sent_v1((x ->> 'id')::uuid) from _t, jsonb_array_elements(v -> 'to_send') x where k = 'l3' and x ->> 'guest' = 'Zz Guest b1';
insert into _t select 'sent2', public.booking_discount_sent_v1((x ->> 'id')::uuid) from _t, jsonb_array_elements(v -> 'to_send') x where k = 'l3' and x ->> 'guest' = 'Zz Guest b1';
insert into _t values ('l4', public.booking_discounts_v1());
reset role;
select is((select total_amount from public.booking_inquiries where id = pg_temp.id('b2')), 9100.00, 'the VIP''s week with the free night is 9,100, 1,300 a night');
select is((select string_agg((x ->> 'amount')::numeric::int::text, '+' order by x ->> 'by_itself' desc) from _t, jsonb_array_elements(v -> 'to_send') x where k = 'l3' and x ->> 'guest' = 'Zz Guest b2'), '532+959', 'both parts are on the list, once each');
select is((select total_amount from public.booking_inquiries where id = pg_temp.id('b5')), 5073.00, 'offered by hand: the booking keeps its price');
select is((select (v ->> 'amount')::numeric from _t where k = 'sent'), 153::numeric, 'marked sent');
select ok((select (v ->> 'already')::boolean from _t where k = 'sent2') and (select count(*) = 1 from public.booking_payments where booking_id = pg_temp.id('b1') and direction = 'out'), 'twice is once');
select is((select public._folio_money_v1(pg_temp.id('b1')) ->> 'credit')::numeric, 0::numeric, 'nothing is owed any more');
select is((select count(*)::int from _t, jsonb_array_elements(v -> 'to_send') x where k = 'l4' and x ->> 'guest' = 'Zz Guest b1'), 0, 'and it leaves the list');

-- 10. a request that ends takes its discount with it; an offer can be taken back
select pg_temp.book('b6', 'a2', 105, 2);
update public.booking_inquiries set status = 'declined' where id = pg_temp.id('b6');
select is((select status from public.booking_discounts where booking_id = pg_temp.id('b6')), 'closed', 'a declined request asks nothing more');
select pg_temp.as_user(pg_temp.id('02'));
insert into _t select 're5', public.booking_discount_decide_v1((x ->> 'id')::uuid, 'reopen') from _t, jsonb_array_elements(v -> 'answered') x where k = 'l4' and x ->> 'guest' = 'Zz Guest b5';
reset role;
select is((select v ->> 'status' from _t where k = 're5'), 'waiting', 'Undo puts it back to waiting');

-- 11. Cassy: the lower price before paying, only in the chat of an earlier stay of the same guest
insert into public.booking_inquiries(id, property_id, guest_id, guest_name, checkin_date, checkout_date, pax, total_amount, deposit_amount, status, source, channel, notes) values
  (pg_temp.id('e1'), pg_temp.h(), pg_temp.id('a1'), 'Zz Earlier', current_date - 60, current_date - 58, 2, 3382, 3382, 'confirmed', 'direct', 'messenger', 'via Messenger (psid 1234567890)');
select pg_temp.book('b7', 'a1', 112, 2); select pg_temp.book('b8', 'a1', 119, 2);
update public.booking_inquiries set notes = 'via Messenger (psid 1234567890)' where id = pg_temp.id('b7'); update public.booking_inquiries set notes = 'via Messenger (psid 5555555555)' where id = pg_temp.id('b8');
set local role service_role;
insert into _t values ('u1', public.booking_discount_upfront_v1(pg_temp.id('b7'), '1234567890')), ('u2', public.booking_discount_upfront_v1(pg_temp.id('b8'), '5555555555')), ('u3', public.booking_discount_upfront_v1(pg_temp.id('b8'), '1234567890')),
  ('u4', public.booking_discount_upfront_v1(pg_temp.id('b7'), '1234567890'));
reset role;
select is((select concat_ws(' ', v ->> 'label', (v ->> 'amount')::numeric::int, (v ->> 'total')::numeric::int, (v ->> 'due')::numeric::int) from _t where k = 'u1'), 'VIP 5% 170 3212 3212', 'their own chat: 170 off, 3,212 to pay');
select is((select v ->> 'due' from _t where k = 'u4'), (select v ->> 'due' from _t where k = 'u1'), 'asked twice, taken off once');
select ok((select not (v ->> 'ok')::boolean from _t where k = 'u2') and (select not (v ->> 'ok')::boolean from _t where k = 'u3'), 'another chat with the same phone number learns nothing');
insert into public.booking_payments(property_id, booking_id, kind, amount, method, received_on, idempotency_key) values (pg_temp.h(), pg_temp.id('b7'), 'stay', 3212, 'messenger_gcash', current_date, 'zz-p2-pay-b7-000001');
select pg_temp.as_user(pg_temp.id('02')); insert into _t values ('l5', public.booking_discounts_v1()); reset role;
select is((select count(*)::int from _t, jsonb_array_elements(v -> 'to_send') x where k = 'l5' and x ->> 'guest' = 'Zz Guest b7'), 0, 'a guest who paid the lower price has nothing coming');

-- 12. what a stay costs
insert into public.airbnb_reservations(property_id, confirmation_code, source, status, checkin_date, checkout_date, host_payout) values
  (pg_temp.h(), 'ZZP2A', 'airbnb', 'completed', (date_trunc('month', now() at time zone 'Asia/Manila') - interval '2 months')::date + 2, (date_trunc('month', now() at time zone 'Asia/Manila') - interval '2 months')::date + 5, 4500),
  (pg_temp.h(), 'DIRECT:zz-p2-mirror', 'direct', 'confirmed', (date_trunc('month', now() at time zone 'Asia/Manila') - interval '2 months')::date + 8, (date_trunc('month', now() at time zone 'Asia/Manila') - interval '2 months')::date + 18, 9999);
alter table public.cleaner_rate_schedule disable trigger user; delete from public.cleaner_rate_schedule where property_id = pg_temp.h(); delete from public.transactions where property_id = pg_temp.h() and txn_type = 'expense'; update public.booking_inquiries set status = 'cancelled' where id = pg_temp.id('e1');
insert into public.transactions(property_id, txn_type, category, source, status, transaction_date, gross_amount) select pg_temp.h(), 'expense', c, s, st, (date_trunc('month', now() at time zone 'Asia/Manila') - interval '2 months')::date + 6, a
  from (values ('cleaning', 'manual', 'confirmed', 700), ('supplies', 'manual', 'confirmed', 40), ('utilities', 'manual', 'confirmed', 540), ('internet', 'manual', 'confirmed', 1500), ('cleaning', 'manual', 'pending_review', 5000), ('cleaning', 'airbnb_email', 'confirmed', 7000), ('unaccounted', 'manual', 'confirmed', 90000)) x(c, s, st, a);
select is(public._pricing_costs_v1(pg_temp.h()) - array['from', 'to', 'sells'], '{"stays": 1, "nights": 3, "stay": 740, "night": 180, "month": 1500, "airbnb": 1500}'::jsonb, 'no cleaning rate and no meter on record, so the expenses stand in: 740 a stay, 180 a night, Airbnb leaves 1,500: unconfirmed rows, Airbnb''s own rows and a direct booking''s mirror are left out');
select is(jsonb_array_length(public._pricing_costs_v1(pg_temp.h()) -> 'sells'), 7, 'how often each weekday sells');
select ok((select public._pricing_costs_v1(pg_temp.id('99')) ->> 'stay') is null, 'a house without records says so');

insert into public.cleaner_rate_schedule(property_id, effective_from, regular_rate, transport_rate) values (pg_temp.h(), current_date - 30, 550, 90);
select is((public._pricing_costs_v1(pg_temp.h()) ->> 'stay')::numeric, (select (v ->> 'clean')::numeric + (v ->> 'transport')::numeric + coalesce((v ->> 'supplies')::numeric, 0) from (select public.advisor_costs_v1(pg_temp.h()) v) c)::numeric(12), 'with a cleaning rate the warnings use the Advisor''s own figure');
insert into public.price_advisor_settings(property_id, settings) values (pg_temp.h(), '{"sup": "75"}') on conflict (property_id) do update set settings = excluded.settings;
select is(public._pricing_costs_v1(pg_temp.h()) ->> 'stay', '715', 'and the supplies someone typed: 550, 90 and 75');
delete from public.pricing_settings where property_id = pg_temp.h();
select ok((select not bool_or((v -> k ->> 'on')::boolean) from (select public._pricing_settings_v1(pg_temp.h()) v) q, unnest(array['weekend', 'holiday', 'soon', 'beside']) k), 'every raise and cut starts switched off, Saturday included');
insert into public.pricing_settings(property_id, value) values (pg_temp.h(), '{"mode": "auto"}');
select is(public.pricing_auto_nights_v1(pg_temp.h(), (now() at time zone 'Asia/Manila')::date, (now() at time zone 'Asia/Manila')::date + 400), '{}'::jsonb, 'Automatic, with every raise and cut off, moves no night: 400 days with their Saturdays, holidays and last-minute nights');
select is(public.get_rate_card_v1(pg_temp.h()) -> 'auto', '{}'::jsonb, 'so the site and Cassy keep the standard rate');

-- 13. a yes is to today's amount: switches, tiers and dates that change while a discount waits (review of 24 Dec 2026)
create function pg_temp.dc(p text, y boolean) returns text language sql stable as $$ select d.status || ' ' || d.amount::int from public.booking_discounts d where d.booking_id = pg_temp.id(p) and d.needs_yes = y $$;
create function pg_temp.tot(p text) returns int language sql stable as $$ select total_amount::int from public.booking_inquiries where id = pg_temp.id(p) $$;
update public.pricing_settings set value = '{}' where property_id = pg_temp.h();
select pg_temp.book('c1', 'a1', 140, 3); select pg_temp.book('c2', 'a2', 147, 3); select pg_temp.book('c3', 'a2', 154, 7); select pg_temp.book('c4', 'a2', 168, 3);
select is(pg_temp.dc('c1', false) || ', ' || pg_temp.dc('c2', true) || ', ' || pg_temp.dc('c3', true), 'due 255, waiting 153, waiting 315', 'a VIP and two Regulars ask for dates');
insert into _t select 'rv0', jsonb_build_object('id', d.id) from public.booking_discounts d where d.booking_id = pg_temp.id('c4') and d.needs_yes;
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('rv1', public.pricing_settings_save_v1('{"discounts_on": false}', 'Everything off'));
insert into _t values ('rv2', public.booking_discounts_v1()), ('rv3', public.booking_discount_decide_v1((select (v ->> 'id')::uuid from _t where k = 'rv0'), 'refund'));
reset role;
select is((select jsonb_array_length(v -> 'waiting') from _t where k = 'rv2'), 0, 'with the switch off nothing is offered');
select is((select v ->> 'outcome' from _t where k = 'rv3'), 'gone', 'and a yes from an old screen gives nothing');
update public.booking_inquiries set status = 'confirmed' where id = pg_temp.id('c1');
select is(pg_temp.dc('c1', false), 'closed 255', 'and a VIP confirmed after it was switched off gets nothing: the line is closed, never deleted');
select is(pg_temp.tot('c1'), 5073, 'the price stays the standard one');
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('rv4', public.pricing_settings_save_v1('{"discounts_on": true}', 'On again'));
insert into _t values ('rv5', public.booking_discounts_v1());
select ok((select count(*) >= 2 from _t, jsonb_array_elements(v -> 'waiting') x where k = 'rv5'), 'switched on again, the list is back');
insert into _t values ('rv6', public.pricing_settings_save_v1('{"tiers": {"returning": {"on": false, "pct": 0}, "regular": {"on": true, "pct": 2}, "vip": {"on": true, "pct": 5}}}', 'Regular 2%'));
reset role;
select is(pg_temp.dc('c2', true), 'waiting 102', 'a tier that changed is worked out again for whoever waits');
select pg_temp.as_user(pg_temp.id('02'));
insert into _t select 'rv7', public.booking_discount_decide_v1((x ->> 'id')::uuid, 'refund') from _t, jsonb_array_elements(v -> 'waiting') x where k = 'rv5' and x ->> 'guest' = 'Zz Guest c3';
reset role;
select is(pg_temp.dc('c3', true), 'due 210', 'a yes on a request of 7 nights');
update public.booking_inquiries set checkout_date = pg_temp.d(156), total_amount = 3382, deposit_amount = 3382 where id = pg_temp.id('c3');
select is(pg_temp.dc('c3', true), 'waiting 68', 'shortened to 2 nights: asked again, with the amount of 2 nights');
update public.booking_inquiries set status = 'confirmed' where id = pg_temp.id('c3');
select is(pg_temp.tot('c3'), 3382, 'and nothing comes off before the new yes');
update public.booking_discounts set amount = 900 where booking_id = pg_temp.id('c2');
select pg_temp.as_user(pg_temp.id('02'));
insert into _t select 'rv8', public.booking_discount_decide_v1((x ->> 'id')::uuid, 'refund') from _t, jsonb_array_elements(v -> 'waiting') x where k = 'rv5' and x ->> 'guest' = 'Zz Guest c2';
reset role;
select is((select (v ->> 'outcome') || ' ' || (v ->> 'amount')::numeric::int from _t where k = 'rv8') || ', ' || pg_temp.dc('c2', true), 'changed 102, waiting 102', 'an amount that is out of date is corrected and shown again, never paid');
-- the amount on the screen that asked, and a booking cancelled through a folio change (second review)
select pg_temp.as_user(pg_temp.id('02'));
insert into _t select 'rv9', public.booking_discount_decide_v1((select (x ->> 'id')::uuid from _t, jsonb_array_elements(v -> 'waiting') x where k = 'rv5' and x ->> 'guest' = 'Zz Guest c2'), 'refund', 153);
reset role;
select is((select (v ->> 'outcome') || ' ' || (v ->> 'amount')::numeric::int from _t where k = 'rv9') || ', ' || pg_temp.dc('c2', true), 'changed 102, waiting 102', 'a yes to the 153 an old screen still shows is not a yes to 102');
insert into _t select 'rv10', jsonb_build_object('id', d.id) from public.booking_discounts d where d.booking_id = pg_temp.id('c2') and d.needs_yes;
select set_config('cascade.folio_change_id', gen_random_uuid()::text, true) is not null as folio \gset
update public.booking_inquiries set status = 'cancelled' where id = pg_temp.id('c2');
select set_config('cascade.folio_change_id', '', true) is not null as folio \gset
select is(pg_temp.dc('c2', true), 'closed 102', 'a booking cancelled in Edit booking leaves the list');
update public.booking_discounts set status = 'waiting' where booking_id = pg_temp.id('c2'); -- even if one were left behind
select pg_temp.as_user(pg_temp.id('02'));
insert into _t select 'rv11', public.booking_discount_decide_v1((select (v ->> 'id')::uuid from _t where k = 'rv10'), 'refund', 102);
reset role;
select is((select v ->> 'outcome' from _t where k = 'rv11'), 'gone', 'and takes no yes');
-- closed because it was no longer earned, then earned again: the same line comes back, asked again and without the old answer
select pg_temp.book('c5', 'a2', 182, 3);
insert into _t select 'rv12', jsonb_build_object('id', d.id) from public.booking_discounts d where d.booking_id = pg_temp.id('c5') and d.needs_yes;
update public.booking_inquiries set guest_id = pg_temp.id('a3') where id = pg_temp.id('c5');
select is(split_part(pg_temp.dc('c5', true), ' ', 1), 'closed', 'a request that turns out to be a Returning guest''s asks nothing');
update public.booking_inquiries set guest_id = pg_temp.id('a2') where id = pg_temp.id('c5');
select is((select d.status || ' ' || (d.id = (select (v ->> 'id')::uuid from _t where k = 'rv12')) || ' ' || (d.decided_at is null) from public.booking_discounts d where d.booking_id = pg_temp.id('c5') and d.needs_yes), 'waiting true true', 'a Regular''s again: the same line waits for a yes again');
select ok((select proconfig @> array['jit=off'] from pg_proc where proname = '_booking_discounts_refresh_v1'), 'working out a discount is not compiled');
update public.pricing_settings set value = '{"mode": "auto", "hi": 1700, "weekend": {"on": true, "pct": 10, "days": [6]}}' where property_id = pg_temp.h();
select is(public.pricing_auto_nights_v1(pg_temp.h(), pg_temp.d(140), pg_temp.d(160)), '{}'::jsonb, 'a raise never lowers a night, even with the highest price under the standard rate');
update public.pricing_settings set value = '{"mode": "auto", "lo": 1900, "soon": {"on": true, "pct": 10, "days": 14}}' where property_id = pg_temp.h();
select is(public.pricing_auto_nights_v1(pg_temp.h(), (now() at time zone 'Asia/Manila')::date, (now() at time zone 'Asia/Manila')::date + 14), '{}'::jsonb, 'and a cut never raises one');

select * from finish();
rollback;
