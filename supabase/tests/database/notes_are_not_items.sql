-- notes_are_not_items (20270131000100): a private booking note is never something to prepare; an open note marked "Request:" is. Synthetic rows; everything rolls back.
begin;
select plan(17);

grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;
grant execute on function public.current_staff_authorized(text, uuid) to authenticated, service_role;

create function pg_temp.as_user(p_uid uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated', 'aal', 'aal1', 'iat', extract(epoch from now())::bigint - 60)::text, true),
         set_config('role', 'authenticated', true);
$$;
create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('e5000400-0000-4000-8000-0000000000' || p)::uuid $$;
create function pg_temp.d(n int) returns date language sql stable as $$ select (now() at time zone 'Asia/Manila')::date + n $$;
create function pg_temp.items(p text) returns text language sql as $$ select coalesce(string_agg(l.label, ' / ' order by l.o), '-') from public.guest_request_items_v1(p) l $$;
grant execute on function pg_temp.as_user(uuid), pg_temp.id(text), pg_temp.d(int) to public;
create temp table _t(k text primary key, v jsonb);
grant all on _t to public;

-- the kind of note that showed on Today on 23 Dec 2026, with made-up people
create temp table _n(note text);
insert into _n values ('Booker Zed Sample is NOT staying (Zed stays at another place nearby). Staying: two aunts, contact Zia S. 0917 123 4567 (both always together). Booker reachable on WhatsApp; downpayment NOT received. Aunts land 8-9 AM, will wait for 2 PM check-in. Max 3 guests explained. Airbnb thread 1234567890, ZZSAMPLE1.');
grant all on _n to public;

insert into auth.users(id, email) select pg_temp.id(u), 'zz-nni-' || u || '@example.com' from unnest(array['01', '02', '03']) u;
insert into public.properties(id, name, is_active) values (pg_temp.id('b1'), 'Zz NNI House', true);
insert into public.staff_access_profiles(user_id, role) values (pg_temp.id('01'), 'admin'), (pg_temp.id('02'), 'cleaner'), (pg_temp.id('03'), 'laundry');
insert into public.staff_property_access(user_id, property_id) select pg_temp.id(u), pg_temp.id('b1') from unnest(array['01', '02', '03']) u;
insert into public.guests(id, property_id, name) values (pg_temp.id('a1'), pg_temp.id('b1'), 'Zz Zed Sample');
insert into public.guest_profile_details(guest_id, property_id, display_name, stay_preferences) select pg_temp.id('a1'), pg_temp.id('b1'), 'Zz Zed Sample', note from _n;
insert into public.airbnb_reservations(id, property_id, confirmation_code, status, guest_name, guest_id, checkin_date, checkout_date) values
  (pg_temp.id('d1'), pg_temp.id('b1'), 'ZZNNI1', 'confirmed', 'Zz Zed Sample', pg_temp.id('a1'), pg_temp.d(1), pg_temp.d(3));
insert into public.calendar_events(id, property_id, uid, source, checkin_date, checkout_date, guest_name, status, linked_reservation_id) values
  (pg_temp.id('e1'), pg_temp.id('b1'), 'zz-nni-next', 'airbnb', pg_temp.d(1), pg_temp.d(3), 'Zz Zed Sample', 'confirmed', pg_temp.id('d1'));

-- what each role is given for this stay
select pg_temp.as_user(pg_temp.id('01')); insert into _t values ('admin', public.guest_prep_memory_v1(pg_temp.id('b1'), 'zz-nni-next'));
select pg_temp.as_user(pg_temp.id('02')); insert into _t values ('cleaner', public.guest_prep_memory_v1(pg_temp.id('b1'), 'zz-nni-next'));
select pg_temp.as_user(pg_temp.id('03')); insert into _t values ('supplies', public.guest_prep_memory_v1(pg_temp.id('b1'), 'zz-nni-next'));
reset role;
update public.guest_profile_details set stay_preferences = stay_preferences || ' || 2026-12-20: ! Request: extra pillow, baby cot | gate code told by phone' where guest_id = pg_temp.id('a1');
select pg_temp.as_user(pg_temp.id('02')); insert into _t values ('cleaner2', public.guest_prep_memory_v1(pg_temp.id('b1'), 'zz-nni-next'));
reset role;

select is((select v -> 'items' from _t where k = 'admin'), '[]'::jsonb, 'admin: a booking note gives nothing to prepare');
select is((select v -> 'items' from _t where k = 'cleaner'), '[]'::jsonb, 'cleaner: a booking note gives nothing to prepare');
select is((select v -> 'items' from _t where k = 'supplies'), '[]'::jsonb, 'supplies: a booking note gives nothing to prepare');
select is((select jsonb_agg((x ->> 'source') || ':' || (x ->> 'label')) from _t, jsonb_array_elements(v -> 'items') x where k = 'cleaner2'), '["preference:extra pillow", "preference:baby cot"]'::jsonb,
  'a request added beside the booking note gives its two items and nothing of the notes around it');

select is(pg_temp.items(null), '-', 'no notes');
select is(pg_temp.items('Extra pillow, AC at 24C'), '-', 'a plain note is not a request');
select is(pg_temp.items(E'2026-12-01: Request: Extra pillow; AC at 24C\nrequest:towels'), 'Extra pillow / AC at 24C / towels', 'date, line break and lower case read as the app reads them');
select is(pg_temp.items('2026-12-01: !! Request: feather-free pillow'), 'feather-free pillow', 'an importance mark in front');
select is(pg_temp.items('Issue: broken lamp || Suggestion: more hooks || Requested a refund'), '-', 'an issue, a suggestion and a sentence that starts like the word are not requests');
select is(pg_temp.items('2026-12-01: [hidden] Request: gift for the wife || [hidden] 2026-12-01: Request: gift || ! [hidden] Request: gift || Request: [hidden] gift'), '-', 'a note marked [hidden] never reaches the list, wherever the marker stands');
select is(pg_temp.items('Request: old fan [addressed 2026-12-02] || Request: old mat [addressed] || Request: new fan'), 'new fan', 'an addressed request is done');
select is(pg_temp.items('Request: '), '-', 'the word alone is nothing');
select is(pg_temp.items('Request: please set the crib beside the big bed, and keep the balcony door locked because our son walks at night'),
  'please set the crib beside the big bed, and keep the balcony door locked...', 'a sentence stays one line and is cut at a word, never in the middle of one');
select is(pg_temp.items('Request: call 0917 123 4567 on arrival'), 'call [hidden] on arrival', 'a phone number is hidden');
select is(pg_temp.items('Request: a, b, c, d, e, f, g'), 'a / b / c / d / e', 'five at most, as before');
select ok(not has_function_privilege('authenticated', 'public.guest_request_items_v1(text)', 'execute') and not has_function_privilege('anon', 'public.guest_request_items_v1(text)', 'execute'), 'the reader is internal');
select is((select md5(replace(prosrc, chr(13), '')) from pg_proc where oid = 'public.guest_prep_memory_v1(uuid,text)'::regprocedure), '358475a019a1b178d839e3baff2838a8', 'guest_prep_memory_v1 is the body this release leaves');
select * from finish();
rollback;
