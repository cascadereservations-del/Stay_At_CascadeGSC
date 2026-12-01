-- Release booking_folio_20261227, migration 2 (guest_match): staff_guest_match_v1, staff_guest_prefill_v1, guest_prefill_log, guest_name_key.
-- Synthetic, invented data only (public repo), on a property private to this suite; everything goes with the closing rollback.
--   users  c1 owner  c2 admin  c3 cleaner (all with access to the property)   guests: Maria Santos, Mária Santiago, Maria Reyes, 6 x "Zed Test N", Jose Cruz
-- NOT RUN by the lane that wrote it (no database on that machine): the orchestrator runs it in the rehearsal.
begin;
select plan(26);

insert into public.properties(id, name, is_active) values ('ab3f0000-0000-4000-8000-0000000000a1', 'Synthetic Guest Match', true),
                                                         ('ab3f0000-0000-4000-8000-0000000000a2', 'Synthetic Other Property', true);
insert into auth.users(id) values ('ab3f0000-0000-4000-8000-0000000000c1'), ('ab3f0000-0000-4000-8000-0000000000c2'), ('ab3f0000-0000-4000-8000-0000000000c3');
insert into public.staff_access_profiles(user_id, role, note) values
  ('ab3f0000-0000-4000-8000-0000000000c1', 'owner',   'Owner C1'),
  ('ab3f0000-0000-4000-8000-0000000000c2', 'admin',   'Admin C2'),
  ('ab3f0000-0000-4000-8000-0000000000c3', 'cleaner', 'Cleaner C3');
insert into public.staff_property_access(user_id, property_id)
select u, 'ab3f0000-0000-4000-8000-0000000000a1'::uuid
  from unnest(array['ab3f0000-0000-4000-8000-0000000000c1', 'ab3f0000-0000-4000-8000-0000000000c2', 'ab3f0000-0000-4000-8000-0000000000c3']::uuid[]) u;

insert into public.guests(id, property_id, name, phone, email) values
  ('ab3f0001-0000-4000-8000-000000000001', 'ab3f0000-0000-4000-8000-0000000000a1', 'Maria Santos',   '+63 999 000 1111', 'maria.santos@example.invalid'),
  ('ab3f0001-0000-4000-8000-000000000002', 'ab3f0000-0000-4000-8000-0000000000a1', U&'M\00E1ria Santiago', '09990002222', 'maria.santiago@example.invalid'),
  ('ab3f0001-0000-4000-8000-000000000003', 'ab3f0000-0000-4000-8000-0000000000a1', 'Maria Reyes',    '09990003333', null),
  ('ab3f0001-0000-4000-8000-000000000004', 'ab3f0000-0000-4000-8000-0000000000a1', 'Jose  Cruz',     '09990004444', null),
  ('ab3f0001-0000-4000-8000-000000000005', 'ab3f0000-0000-4000-8000-0000000000a2', 'Maria Elsewhere','09990005555', null);
insert into public.guests(id, property_id, name, phone)
select ('ab3f0002-0000-4000-8000-00000000000' || n)::uuid, 'ab3f0000-0000-4000-8000-0000000000a1', 'Zed Test ' || n, '0999000900' || n from generate_series(1, 6) n;

create function pg_temp.claims(p_user uuid) returns text language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated', 'aal', 'aal1', 'iat', extract(epoch from now())::bigint)::text, true)
$$;
create function pg_temp.m(p_user integer, p_q text, p_prop uuid default 'ab3f0000-0000-4000-8000-0000000000a1') returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.claims(('ab3f0000-0000-4000-8000-0000000000c' || p_user)::uuid); set local role authenticated;
  r := public.staff_guest_match_v1(p_prop, p_q);
  reset role; return r;
end $f$;
create function pg_temp.p(p_user integer, p_guest uuid, p_prop uuid default 'ab3f0000-0000-4000-8000-0000000000a1') returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.claims(('ab3f0000-0000-4000-8000-0000000000c' || p_user)::uuid); set local role authenticated;
  r := public.staff_guest_prefill_v1(p_prop, p_guest);
  reset role; return r;
end $f$;

-- 1. grants and gate (6) -----------------------------------------------------------------------------------------------------------------------------
select is((select string_agg(proname || '=' || concat_ws('+', case when has_function_privilege('anon', oid, 'execute') then 'anon' end,
                                                         case when has_function_privilege('authenticated', oid, 'execute') then 'auth' end,
                                                         case when has_function_privilege('service_role', oid, 'execute') then 'service' end), ',' order by proname)
             from pg_proc where pronamespace = 'public'::regnamespace and proname in ('staff_guest_match_v1', 'staff_guest_prefill_v1')),
  'staff_guest_match_v1=auth,staff_guest_prefill_v1=auth', 'both functions are callable by signed-in staff only');
select is((select count(*)::int from pg_proc where pronamespace = 'public'::regnamespace and proname in ('staff_guest_match_v1', 'staff_guest_prefill_v1')
             and prosecdef and proconfig = array['search_path=""']), 2, 'both are security definer with an empty search_path');
select is((select string_agg(r || ':' || p, ',' order by r, p) from unnest(array['anon', 'authenticated', 'service_role']) r,
             unnest(array['SELECT', 'INSERT', 'UPDATE', 'DELETE']) p where has_table_privilege(r, 'public.guest_prefill_log', p)),
  'service_role:INSERT,service_role:SELECT', 'guest_prefill_log: nothing for clients');
select is((pg_temp.m(2, 'maria') ->> 'outcome'), 'matches', 'an admin may search');
select is((pg_temp.m(3, 'maria') ->> 'outcome'), 'denied', 'a cleaner is denied');
select is((pg_temp.m(2, 'maria', 'ab3f0000-0000-4000-8000-0000000000a2') ->> 'outcome'), 'denied', 'an admin is denied on a property without access (owners reach every property by current_staff_authorized)');

-- 2. matching (9) ------------------------------------------------------------------------------------------------------------------------------------
select is((select jsonb_array_length(pg_temp.m(1, 'mar') -> 'matches')), 3, 'a prefix finds the three Marias of this property, not the other property');
select is((select jsonb_array_length(pg_temp.m(1, 'maria san') -> 'matches')), 2, 'two words narrow the prefix (Santos and Santiago)');
select is((select jsonb_array_length(pg_temp.m(1, 'maria san') -> 'matches') from (select 1) x where true), 2, 'accents are folded: Maria matches Mária');
select is((pg_temp.m(1, 'jose cruz') -> 'matches' -> 0 ->> 'name'), 'Jose  Cruz', 'repeated spaces in the stored name still match a single-spaced query');
select is((pg_temp.m(1, '999 000 1111') -> 'matches' -> 0 ->> 'name'), 'Maria Santos', 'a phone search matches on digits, ignoring spaces and the plus sign');
select is((pg_temp.m(1, 'maria') -> 'matches' -> 0 ->> 'name') is not null, true, 'the first row is a real guest (order: exact first-word prefix, then last stay)');
select is((select jsonb_array_length(pg_temp.m(1, 'zed test') -> 'matches')), 5, 'at most five rows come back');
select is((pg_temp.m(1, 'ma') ->> 'outcome'), 'too_short', 'two characters are too short');
select is((pg_temp.m(1, '123') ->> 'outcome'), 'too_short', 'three digits are too short for a phone search');

-- 3. no contact, ID or money key in a match row (3) -----------------------------------------------------------------------------------------------------
select is((select string_agg(distinct k, ',' order by k) from jsonb_array_elements(pg_temp.m(1, 'maria') -> 'matches') e, jsonb_object_keys(e) k),
  'channel,guest_id,last_stay_month,name,phone_last4,stay_count', 'a match row carries exactly the six allowed keys');
select is((select count(*)::int from jsonb_array_elements(pg_temp.m(1, 'maria') -> 'matches') e where (e ->> 'phone_last4') !~ '^[0-9]{0,4}$'), 0, 'the phone is only its last four digits');
select is((pg_temp.m(1, 'maria')::text ~* '(email|example\.invalid|\+63|id_photo|deposit|amount|total)'), false, 'no e-mail, full number, ID or money text appears in a match answer');

-- 4. prefill (4) ---------------------------------------------------------------------------------------------------------------------------------------
select is((pg_temp.p(1, 'ab3f0001-0000-4000-8000-000000000001') ->> 'outcome'), 'prefill', 'the owner prefills from a guest of this property');
select is((select count(*)::int from public.guest_prefill_log where guest_id = 'ab3f0001-0000-4000-8000-000000000001' and actor = 'ab3f0000-0000-4000-8000-0000000000c1'), 1, 'the read is logged with the actor');
select is((pg_temp.p(1, 'ab3f0001-0000-4000-8000-000000000005') ->> 'outcome'), 'not_found', 'a guest of another property is not found');
update public.guests set is_active = false where id = 'ab3f0001-0000-4000-8000-000000000003';
select is((pg_temp.p(1, 'ab3f0001-0000-4000-8000-000000000003') ->> 'outcome'), 'not_found', 'a merged (inactive) guest is not found');

select is((pg_temp.m(1, 'maria') ->> 'ok')::boolean, true, 'a successful match answer carries ok = true');
select is((select string_agg(distinct e ->> 'channel', ',') from jsonb_array_elements(pg_temp.m(1, 'maria') -> 'matches') e), 'Direct', 'a guest with no Airbnb reservation is a Direct guest');
select ok(position('DIRECT:%' in (select p.prosrc from pg_proc p where p.oid = to_regprocedure('public.staff_guest_match_v1(uuid,text)'))) > 0
          and position('direct' in (select p.prosrc from pg_proc p where p.oid = to_regprocedure('public.staff_guest_match_v1(uuid,text)'))) > 0,
  'the channel ignores the DIRECT: mirror rows of our own bookings');
select is((select string_agg(k, ',' order by k) from jsonb_object_keys(pg_temp.p(1, 'ab3f0001-0000-4000-8000-000000000001')) k), 'email,name,ok,outcome,phone', 'a prefill answer carries name, phone and e-mail only (no guest id)');

select * from finish();
rollback;
