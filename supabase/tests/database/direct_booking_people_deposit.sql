-- direct_booking_people_deposit (20270131000200): the deposit sent with a booking, the people named on the site, and what the guest's page and the admin's request row read.
-- Synthetic rows; everything rolls back.
begin;
select plan(27);

grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;
grant execute on function public.current_staff_authorized(text, uuid) to authenticated, service_role;

create function pg_temp.as_user(p_uid uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated', 'aal', 'aal1', 'iat', extract(epoch from now())::bigint - 60)::text, true),
         set_config('role', 'authenticated', true);
$$;
create function pg_temp.try(p text) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  execute p into r;
  return coalesce(r, 'null'::jsonb);
exception when others then
  return jsonb_build_object('err', sqlstate);
end $f$;
create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('e5000500-0000-4000-8000-0000000000' || p)::uuid $$;
create function pg_temp.d(n int) returns date language sql stable as $$ select (now() at time zone 'Asia/Manila')::date + n $$;
grant execute on function pg_temp.as_user(uuid), pg_temp.try(text), pg_temp.id(text), pg_temp.d(int) to public;
create temp table _t(k text primary key, v jsonb);
grant all on _t to public;

-- the one house the pay and booking functions know
insert into public.properties(id, name, is_active) values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Zz DBP House', true) on conflict (id) do nothing;
insert into auth.users(id, email) select pg_temp.id(u), 'zz-dbp-' || u || '@example.com' from unnest(array['01', '02', '03']) u;
insert into public.staff_access_profiles(user_id, role) values (pg_temp.id('01'), 'admin'), (pg_temp.id('02'), 'cleaner'), (pg_temp.id('03'), 'supplies');
insert into public.staff_property_access(user_id, property_id) select pg_temp.id(u), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'::uuid from unnest(array['01', '02', '03']) u;
insert into public.guests(id, property_id, name) values (pg_temp.id('a1'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Zz Rey Sample');
insert into public.guest_companions(id, guest_id, property_id, name, id_photo_path, created_at) values
  (pg_temp.id('c1'), pg_temp.id('a1'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Zz Rey Sample', 'zzdbp/rey.jpg', now() - interval '90 days'),
  (pg_temp.id('c2'), pg_temp.id('a1'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Zz Sol Before', 'zzdbp/sol.jpg', now() - interval '89 days');
insert into public.booking_inquiries(id, property_id, guest_id, guest_name, guest_phone, guest_email, checkin_date, checkout_date, pax, total_amount, deposit_amount, security_deposit_required, status, source, notes) values
  (pg_temp.id('b1'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', pg_temp.id('a1'), 'Zz Rey Sample', '+63 917 555 0101', 'rey@example.com', pg_temp.d(200), pg_temp.d(203), 2, 5073, 5073, 800, 'pending', 'direct', 'With: Zz Tess New. Paying by GCash'),
  (pg_temp.id('b2'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', pg_temp.id('a1'), 'Zz Hugo Relative', '+63 917 555 0101', null, pg_temp.d(210), pg_temp.d(212), 1, 3400, 3400, 800, 'pending', 'direct', null);

-- 1. the people named on the site
insert into _t values ('p1', public.set_direct_stay_people_v1(pg_temp.id('b1'), array['Zz Tess New', 'zz tess new', 'Call 0917 555 0102', 'Mia, Jr.'])),
  ('p2', public.set_direct_stay_people_v1(pg_temp.id('b2'), '{}'::text[])), ('p3', public.set_direct_stay_people_v1(pg_temp.id('b1'), array['Someone Else'])),
  ('p4', public.set_direct_stay_people_v1(pg_temp.id('ff'), array['Someone Else']));
select is((select names from public.stay_staying where stay_uid = 'cascade-direct-' || pg_temp.id('b1')), 'Zz Rey Sample, Zz Tess New, Mia Jr.', 'the booker first, each name once, no phone number, a comma never splits a name');
select is((select left_out from public.stay_staying where stay_uid = 'cascade-direct-' || pg_temp.id('b1')), array[pg_temp.id('c2')], 'a companion of an earlier visit who is not named is left off this stay');
select is((select count(*)::int from public.guest_companions where guest_id = pg_temp.id('a1')), 2, 'their record is not touched');
select is((select v ->> 'reason' from _t where k = 'p3'), 'already_set', 'names already on the stay are never overwritten');
select is((select v ->> 'reason' from _t where k = 'p4'), 'not_found', 'an unknown booking is refused');
select is((select count(*)::int from public.stay_staying_history where idempotency_key = 'site:' || pg_temp.id('b1')), 1, 'kept in the history');

-- 2. what the admin's request row reads
select pg_temp.as_user(pg_temp.id('01')); insert into _t values ('d_admin', pg_temp.try($$select public.staff_inquiry_details_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd')$$));
select pg_temp.as_user(pg_temp.id('02')); insert into _t values ('d_cleaner', pg_temp.try($$select public.staff_inquiry_details_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd')$$));
reset role;
select is((select v -> pg_temp.id('b1')::text ->> 'people' from _t where k = 'd_admin'), 'Zz Rey Sample, Zz Tess New, Mia Jr.', 'admin reads who is coming');
select is((select v -> pg_temp.id('b1')::text ->> 'phone' from _t where k = 'd_admin'), '+63 917 555 0101', 'and how to reach them');
select is((select (v -> pg_temp.id('b1')::text ->> 'deposit')::numeric from _t where k = 'd_admin'), 800::numeric, 'and the refundable deposit');
select is((select v ->> 'err' from _t where k = 'd_cleaner'), '42501', 'a cleaner is refused');

-- 3. the guest's private page
insert into public.guest_access_tokens(property_id, booking_type, booking_id, token_hash, expires_at) values
  ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'direct', pg_temp.id('b1'), repeat('a1', 32), now() + interval '1 day'), ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'direct', pg_temp.id('b2'), repeat('b2', 32), now() + interval '1 day');
select is(public.guest_booking_status_v1(repeat('a1', 32)) -> 'security_deposit_paid', 'false'::jsonb, 'before confirmation: the deposit is not in');

-- 4. the receipt: 5,873 = the stay 5,073 + the deposit 800; the second one is the stay alone; the host confirms on the receipt path
create temp table _e as select b, public.record_payment_evidence_candidate(b, 'receipt_ocr', 'receipt:zz-dbp-' || k, repeat(k, 64), 'zz-dbp-synthetic-receipt-' || k, 'ocr-v1', now(), a, 'PHP', 'ZZDBPREF' || k, null, array['gcash_qr']) as e, a, k
  from (values (pg_temp.id('b1'), 5873, '1'), (pg_temp.id('b2'), 3400, '2')) x(b, a, k);
alter table _e add column c uuid;
update _e set c = public.compare_booking_payment_evidence(b, array[e]);
grant select on _e to public;
set local role service_role;
insert into _t select 'tg', public.telegram_receipt_check_v1(c) from _e where k = '1';
insert into _t values ('tg_none', public.telegram_receipt_check_v1(pg_temp.id('ff')));
insert into _t select 'shop', to_jsonb(count(*)) from public.inventory_shopping_list;
reset role;
select is((select concat_ws('|', v ->> 'booking_id', (v ->> 'amount')::numeric, v ->> 'reference') from _t where k = 'tg'), pg_temp.id('b1')::text || '|5873.00|ZZDBPREF1', 'Telegram reads the booking, amount and reference of one receipt card');
select is((select v from _t where k = 'tg_none'), null, 'an unknown card reads nothing');
select ok((select v is not null from _t where k = 'shop'), 'the order sheet reads the shopping list');
select ok(not has_table_privilege('service_role', 'public.payment_evidence_comparisons', 'select') and not has_function_privilege('authenticated', 'public.telegram_receipt_check_v1(uuid)', 'execute'), 'the evidence tables stay closed');
select pg_temp.as_user(pg_temp.id('01'));
insert into _t select 'conf' || k, pg_temp.try(format('select public.staff_confirm_direct_booking_v1(%L, null, null, %s, null, %L, %L)', b, a, c, 'zz-dbp-onetap-key-000' || k)) from _e;
reset role;
select is((select string_agg(v ->> 'outcome', ',' order by k) from _t where k like 'conf%'), 'confirmed,confirmed', 'both confirm from their receipt');
select is((select string_agg(kind || ':' || amount || ':' || reference || ':' || direction, ', ' order by kind desc) from public.booking_payments where booking_id = pg_temp.id('b1')),
  'stay:5073.00:ZZDBPREF1:in, security_deposit:800.00:ZZDBPREF1:in', 'one receipt for the stay plus the deposit is written as both');
select is((select string_agg(kind || ':' || amount, ', ') from public.booking_payments where booking_id = pg_temp.id('b2')), 'stay:3400.00', 'the stay alone writes no deposit');
select is(public.guest_booking_status_v1(repeat('a1', 32)) -> 'security_deposit_paid', 'true'::jsonb, 'the guest''s page says the deposit is in');
select is(public.guest_booking_status_v1(repeat('b2', 32)) -> 'security_deposit_paid', 'false'::jsonb, 'and says it is still due on the other');

-- 5. the ID page: this stay's people, under the name on this booking
insert into _t values ('ctx1', public.intake_guest_context_v1(repeat('a1', 32))), ('ctx2', public.intake_guest_context_v1(repeat('b2', 32)));
select is((select string_agg(x ->> 'name' || ':' || (x ->> 'has_id'), ', ' order by o) from _t, jsonb_array_elements(v -> 'people') with ordinality y(x, o) where k = 'ctx1'),
  'Zz Rey Sample:true, Zz Tess New:false, Mia Jr.:false', 'the named people wait for their ID; the earlier companion is not listed');
insert into public.guest_companions(guest_id, property_id, name) values (pg_temp.id('a1'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Zz Teresa Newman');
insert into _t values ('ctx3', public.intake_guest_context_v1(repeat('a1', 32)));
select is((select string_agg(x ->> 'name' || ':' || (x ->> 'saved'), ', ' order by o) from _t, jsonb_array_elements(v -> 'people') with ordinality y(x, o) where k = 'ctx3'),
  'Zz Rey Sample:true, Zz Teresa Newman:true, Zz Tess New:false', 'a name corrected on the form takes the place of a typed one: three people, not four');
select is((select guest_name from public.intake_resolve_v1(repeat('b2', 32))), 'Zz Hugo Relative', 'the page greets the name on this booking, not the one saved for the phone');

-- 6. a hold that ended but is not released yet
insert into public.booking_inquiries(id, property_id, guest_name, guest_phone, checkin_date, checkout_date, pax, total_amount, deposit_amount, status, source, submitted_at) values
  (pg_temp.id('b3'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Zz Late Hold', '+63 917 555 0177', pg_temp.d(220), pg_temp.d(222), 1, 3400, 3400, 'pending', 'direct', now() - interval '25 hours'),
  (pg_temp.id('b4'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Zz Late Free', '+63 917 555 0178', pg_temp.d(230), pg_temp.d(232), 1, 3400, 3400, 'pending', 'direct', now() - interval '25 hours');
insert into public.booking_holds(property_id, booking_id, checkin_date, checkout_date, status, expires_at, idempotency_key) values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', pg_temp.id('b3'), pg_temp.d(220), pg_temp.d(222), 'active', now() - interval '30 minutes', 'zz-dbp-hold-b3-0001');
insert into _t select 'sup', public.supersede_pending_direct_requests_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', null, '+63 917 555 0177', pg_temp.d(220), pg_temp.d(222));
select isnt((select status::text from public.booking_inquiries where id = pg_temp.id('b3')), 'pending', 'the same guest''s new request takes over dates still held by their ended hold');
insert into _t select 'sup2', public.supersede_pending_direct_requests_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', null, '+63 917 555 0178', pg_temp.d(230), pg_temp.d(232));
select is((select status from public.booking_inquiries where id = pg_temp.id('b4')), 'pending', 'an old request that holds nothing is left alone, as today');

-- 7. supplies reads its own payments
select pg_temp.as_user(pg_temp.id('03')); insert into _t values ('pay_s', pg_temp.try('select public.staff_pay_my_requests_v1()'));
reset role;
select ok((select v ->> 'err' is null from _t where k = 'pay_s'), 'supplies may ask for their own payments');
select ok(not has_function_privilege('anon', 'public.set_direct_stay_people_v1(uuid,text[])', 'execute') and not has_function_privilege('authenticated', 'public.set_direct_stay_people_v1(uuid,text[])', 'execute'),
  'only the booking function sets the people');

select * from finish();
rollback;
