begin;
select plan(131);

-- Release guide_code_20261231: guide_code_v1 (the Airbnb confirmation code opens the guide: a stay state and a session token) and the verify_booking leak fix
-- (names only for the server, try limits for anon and authenticated, the placeholder-name hole closed).
-- Synthetic fixtures only (codes HMZZ..., names "Zz ..." / "Zq ...", uids zz-gc-*); every expectation is worked by hand from the fixture; dates are relative to the Manila date, which is fixed
-- inside the transaction. Real stays on a rehearsal copy are cancelled first (rolled back with the suite) so a real stay can never answer a fixture date.
-- Fixture stays (T = Manila today), code -> stay:
--   HMZZAC0001 "Zz Alpha Guest"  in T-1 out T+2     active, token          HMZZFU0001 "Zz Future Guest"   in T+10 out T+12  active, token null
--   HMZZB30001 "Zz Three Guest"  in T+3 out T+5     token (edge)           HMZZB40001 "Zz Four Guest"     in T+4  out T+6   token null (edge)
--   HMZZE20001 "Zz Endtwo Guest" in T-6 out T-2     ended (edge)           HMZZE10001 "Zz Endone Guest"   in T-5  out T-1   active, token (edge)
--   HMZZCX0001 reservation cancelled                ended                  HMZZCC0001 calendar stay cancelled, reservation confirmed -> not_yet
--   HMZZNL0001 not linked, out T+3 -> not_yet; HMZZNL0002 not linked, out T-5 -> ended
--   HMZZPH0001 placeholder name "Reserved" in T out T+1                    HMZZFB0001 calendar name empty, reservation name "Zq Fallback Person" in T-2 out T+1
--   HMZZCH0001 head "Zz Chain Person" in T-12 out T-11, HMZZCH0002 extension in T-11 out T+1 (one thread, 13 nights)
--   HMZZPR0001 calendar name "Reserved", reservation "Zq Realname Person" in T+2 out T+3 (first name Zq)   HMZZMV0001 reservation moved later: in T+7, calendar still T+6 out T+8 -> not_yet
--   HMZZBU0001 "Zz Busy Guest" in T+1 out T+3 (20 sessions -> busy)        verify only: "Zz Old Guest" in T-30 out T-27 (expired)
-- Run: scripts/recovery/p6/migration-rehearsal-on-host.sh <backup-set> supabase/releases/guide_code_20261231.release.json supabase/tests/database/guide_code.sql

-- baseline grants for a --no-acl rehearsal restore (idempotent, rolled back with the suite)
grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt(), auth.role() to anon, authenticated, service_role;
grant execute on function public.guide_session_v1(date, text, text, uuid), public.guide_secrets_v1(text) to anon, authenticated;

create temp table _t(k text primary key, v jsonb);
grant all on _t to public;
-- run one statement as a role, then back to the session role; an error comes back as {err, msg}
create function pg_temp.run(p_role text, p_sql text) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform set_config('role', p_role, true);
  begin
    execute p_sql into r;
  exception when others then
    r := jsonb_build_object('err', sqlstate, 'msg', sqlerrm);
  end;
  perform set_config('role', 'none', true);
  return coalesce(r, 'null'::jsonb);
end $f$;
grant execute on function pg_temp.run(text, text) to public;
create function pg_temp.today() returns date language sql stable as $$ select (now() at time zone 'Asia/Manila')::date $$;
grant execute on function pg_temp.today() to public;
create function pg_temp.d(p int) returns date language sql stable as $$ select (now() at time zone 'Asia/Manila')::date + p $$;
grant execute on function pg_temp.d(int) to public;
create function pg_temp.hdr(p_ip text) returns text language sql as $$ select set_config('request.headers', json_build_object('cf-connecting-ip', p_ip)::text, true) $$;
grant execute on function pg_temp.hdr(text) to public;
create function pg_temp.hdrx(p_xff text) returns text language sql as $$ select set_config('request.headers', json_build_object('x-forwarded-for', p_xff)::text, true) $$;
grant execute on function pg_temp.hdrx(text) to public;
create function pg_temp.nohdr() returns text language sql as $$ select set_config('request.headers', '', true) $$;
grant execute on function pg_temp.nohdr() to public;
-- guide_code_v1 as anon
create function pg_temp.gc(p_code text, p_dev text default 'zz-dev') returns jsonb language sql as $$
  select pg_temp.run('anon', format('select public.guide_code_v1(%L, %L)', p_code, p_dev))
$$;
grant execute on function pg_temp.gc(text, text) to public;
-- verify_booking as a role
create function pg_temp.vb(p_role text, p_date date, p_init text default null) returns jsonb language sql as $$
  select pg_temp.run(p_role, format('select public.verify_booking(%L::date, %L)', p_date, p_init))
$$;
grant execute on function pg_temp.vb(text, date, text) to public;
create function pg_temp.gs(p_date date, p_init text, p_dev text default 'zz-gs') returns jsonb language sql as $$
  select pg_temp.run('anon', format('select public.guide_session_v1(%L::date, %L, %L, %L::uuid)', p_date, p_init, p_dev, '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'))
$$;
grant execute on function pg_temp.gs(date, text, text) to public;
-- n bad (malformed) codes from the current address, each with its own device id; returns how many answered not_found
create function pg_temp.bad(p_n int) returns int language plpgsql as $f$
declare n int := 0;
begin
  for g in 1..p_n loop
    if pg_temp.gc('bad', 'zz-bad-' || g || '-' || clock_timestamp()) = '{"ok": false, "outcome": "not_found"}'::jsonb then n := n + 1; end if;
  end loop;
  return n;
end $f$;
grant execute on function pg_temp.bad(int) to public;
-- n unknown but well-formed codes (a not_yet answer each)
create function pg_temp.ny(p_n int) returns int language plpgsql as $f$
declare n int := 0;
begin
  for g in 1..p_n loop
    if pg_temp.gc('HMZZUN0001', 'zz-ny-' || g) = '{"ok": true, "state": "not_yet"}'::jsonb then n := n + 1; end if;
  end loop;
  return n;
end $f$;
grant execute on function pg_temp.ny(int) to public;
-- n date-only / wrong-initial / right-initial verify_booking calls as anon; returns how many were answered (found true)
create function pg_temp.vbn(p_n int, p_date date, p_init text) returns int language plpgsql as $f$
declare n int := 0;
begin
  for g in 1..p_n loop
    if (pg_temp.vb('anon', p_date, p_init) ->> 'found') = 'true' then n := n + 1; end if;
  end loop;
  return n;
end $f$;
grant execute on function pg_temp.vbn(int, date, text) to public;

-- throttle rows of one address key (verify_booking kinds and guide_code kinds hold md5 of the address; guide_session_v1 holds ip:<address>)
create function pg_temp.rows(p_like text) returns bigint language sql as $$ select count(*) from public.guide_auth_attempts where client like p_like $$;
grant execute on function pg_temp.rows(text) to public;
-- the house (CI's empty database has no property row; production and backup rehearsals do)
insert into public.properties(id, name, is_active) values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Cascade Hideaway', true) on conflict (id) do nothing;
-- real stays and reservations on a rehearsal copy must not answer a fixture date or code: cancel them for the length of this suite (triggers off, rolled back)
alter table public.calendar_events disable trigger user;
alter table public.airbnb_reservations disable trigger user;
update public.calendar_events set status = 'cancelled' where status = 'confirmed';
update public.airbnb_reservations set status = 'cancelled' where status <> 'cancelled';
delete from public.guide_auth_attempts;

insert into public.airbnb_reservations(id, confirmation_code, status, guest_name, checkin_date, checkout_date) values
  ('c0de0000-0000-4000-8000-000000000001', 'HMZZAC0001', 'confirmed', 'Zz Alpha Guest', pg_temp.d(-1), pg_temp.d(2)),
  ('c0de0000-0000-4000-8000-000000000002', 'HMZZFU0001', 'confirmed', 'Zz Future Guest', pg_temp.d(10), pg_temp.d(12)),
  ('c0de0000-0000-4000-8000-000000000003', 'HMZZB30001', 'confirmed', 'Zz Three Guest', pg_temp.d(3), pg_temp.d(5)),
  ('c0de0000-0000-4000-8000-000000000004', 'HMZZB40001', 'confirmed', 'Zz Four Guest', pg_temp.d(4), pg_temp.d(6)),
  ('c0de0000-0000-4000-8000-000000000005', 'HMZZE20001', 'confirmed', 'Zz Endtwo Guest', pg_temp.d(-6), pg_temp.d(-2)),
  ('c0de0000-0000-4000-8000-000000000006', 'HMZZE10001', 'confirmed', 'Zz Endone Guest', pg_temp.d(-5), pg_temp.d(-1)),
  ('c0de0000-0000-4000-8000-000000000007', 'HMZZCX0001', 'cancelled', 'Zz Cancelled Guest', pg_temp.d(0), pg_temp.d(2)),
  ('c0de0000-0000-4000-8000-000000000008', 'HMZZCC0001', 'confirmed', 'Zz Calcancel Guest', pg_temp.d(5), pg_temp.d(7)),
  ('c0de0000-0000-4000-8000-000000000009', 'HMZZNL0001', 'confirmed', 'Zz Unlinked Guest', pg_temp.d(1), pg_temp.d(3)),
  ('c0de0000-0000-4000-8000-00000000000a', 'HMZZNL0002', 'confirmed', 'Zz Unlinkedold Guest', pg_temp.d(-9), pg_temp.d(-5)),
  ('c0de0000-0000-4000-8000-00000000000b', 'HMZZPH0001', 'confirmed', null, pg_temp.d(0), pg_temp.d(1)),
  ('c0de0000-0000-4000-8000-00000000000c', 'HMZZFB0001', 'confirmed', 'Zq Fallback Person', pg_temp.d(-2), pg_temp.d(1)),
  ('c0de0000-0000-4000-8000-00000000000d', 'HMZZCH0001', 'confirmed', 'Zz Chain Person', pg_temp.d(-12), pg_temp.d(-11)),
  ('c0de0000-0000-4000-8000-00000000000e', 'HMZZCH0002', 'confirmed', 'Zz Chain Person', pg_temp.d(-11), pg_temp.d(1)),
  ('c0de0000-0000-4000-8000-00000000000f', 'HMZZBU0001', 'confirmed', 'Zz Busy Guest', pg_temp.d(1), pg_temp.d(3)),
  ('c0de0000-0000-4000-8000-000000000011', 'HMZZPR0001', 'confirmed', 'Zq Realname Person', pg_temp.d(2), pg_temp.d(3)),
  ('c0de0000-0000-4000-8000-000000000012', 'HMZZMV0001', 'confirmed', 'Zz Moved Guest', pg_temp.d(7), pg_temp.d(9));
insert into public.calendar_events(id, property_id, uid, source, checkin_date, checkout_date, guest_name, status, raw_summary, linked_reservation_id) values
  ('ca1e0000-0000-4000-8000-000000000001', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-gc-a1', 'airbnb', pg_temp.d(-1), pg_temp.d(2), 'Zz Alpha Guest', 'confirmed', 'Reserved', 'c0de0000-0000-4000-8000-000000000001'),
  ('ca1e0000-0000-4000-8000-000000000002', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-gc-fu', 'airbnb', pg_temp.d(10), pg_temp.d(12), 'Zz Future Guest', 'confirmed', 'Reserved', 'c0de0000-0000-4000-8000-000000000002'),
  ('ca1e0000-0000-4000-8000-000000000003', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-gc-b3', 'airbnb', pg_temp.d(3), pg_temp.d(5), 'Zz Three Guest', 'confirmed', 'Reserved', 'c0de0000-0000-4000-8000-000000000003'),
  ('ca1e0000-0000-4000-8000-000000000004', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-gc-b4', 'airbnb', pg_temp.d(4), pg_temp.d(6), 'Zz Four Guest', 'confirmed', 'Reserved', 'c0de0000-0000-4000-8000-000000000004'),
  ('ca1e0000-0000-4000-8000-000000000005', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-gc-e2', 'airbnb', pg_temp.d(-6), pg_temp.d(-2), 'Zz Endtwo Guest', 'confirmed', 'Reserved', 'c0de0000-0000-4000-8000-000000000005'),
  ('ca1e0000-0000-4000-8000-000000000006', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-gc-e1', 'airbnb', pg_temp.d(-5), pg_temp.d(-1), 'Zz Endone Guest', 'confirmed', 'Reserved', 'c0de0000-0000-4000-8000-000000000006'),
  ('ca1e0000-0000-4000-8000-000000000007', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-gc-cx', 'airbnb', pg_temp.d(0), pg_temp.d(2), 'Zz Cancelled Guest', 'cancelled', 'Reserved', 'c0de0000-0000-4000-8000-000000000007'),
  ('ca1e0000-0000-4000-8000-000000000008', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-gc-cc', 'airbnb', pg_temp.d(5), pg_temp.d(7), 'Zz Calcancel Guest', 'cancelled', 'Reserved', 'c0de0000-0000-4000-8000-000000000008'),
  ('ca1e0000-0000-4000-8000-00000000000b', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-gc-ph', 'airbnb', pg_temp.d(0), pg_temp.d(1), 'Reserved', 'confirmed', 'Reserved', 'c0de0000-0000-4000-8000-00000000000b'),
  ('ca1e0000-0000-4000-8000-00000000000c', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-gc-fb', 'airbnb', pg_temp.d(-2), pg_temp.d(1), null, 'confirmed', 'Reserved', 'c0de0000-0000-4000-8000-00000000000c'),
  ('ca1e0000-0000-4000-8000-00000000000d', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-gc-ch1', 'airbnb', pg_temp.d(-12), pg_temp.d(-11), 'Zz Chain Person', 'confirmed', 'Reserved', 'c0de0000-0000-4000-8000-00000000000d'),
  ('ca1e0000-0000-4000-8000-00000000000e', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-gc-ch2', 'airbnb', pg_temp.d(-11), pg_temp.d(1), 'Zz Chain Person', 'confirmed', 'Reserved', 'c0de0000-0000-4000-8000-00000000000e'),
  ('ca1e0000-0000-4000-8000-00000000000f', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-gc-bu', 'airbnb', pg_temp.d(1), pg_temp.d(3), 'Zz Busy Guest', 'confirmed', 'Reserved', 'c0de0000-0000-4000-8000-00000000000f'),
  ('ca1e0000-0000-4000-8000-000000000011', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-gc-pr', 'airbnb', pg_temp.d(2), pg_temp.d(3), 'Reserved', 'confirmed', 'Reserved', 'c0de0000-0000-4000-8000-000000000011'),
  ('ca1e0000-0000-4000-8000-000000000012', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-gc-mv', 'airbnb', pg_temp.d(6), pg_temp.d(8), 'Zz Moved Guest', 'confirmed', 'Reserved', 'c0de0000-0000-4000-8000-000000000012'),
  ('ca1e0000-0000-4000-8000-000000000010', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-gc-old', 'airbnb', pg_temp.d(-30), pg_temp.d(-27), 'Zz Old Guest', 'confirmed', 'Reserved', null);
select pg_temp.nohdr();

-- =============================================================================================================================================
-- 1. Shape
-- =============================================================================================================================================
select has_function('public', 'guide_code_v1', array['text', 'text'], 'guide_code_v1(text, text) exists');
select is((select count(*) from pg_proc where proname = 'guide_code_v1' and pronamespace = 'public'::regnamespace), 1::bigint, 'one guide_code_v1, no overload');
select is((select count(*) from pg_proc where proname = 'verify_booking' and pronamespace = 'public'::regnamespace), 1::bigint, 'one verify_booking, no overload');
select ok(has_function_privilege('anon', 'public.guide_code_v1(text,text)', 'execute') and has_function_privilege('authenticated', 'public.guide_code_v1(text,text)', 'execute'),
  'grants: anon and authenticated run guide_code_v1');
select ok(not has_function_privilege('service_role', 'public.guide_code_v1(text,text)', 'execute'), 'grants: service_role does not run guide_code_v1 (guest door only)');
select ok(has_function_privilege('anon', 'public.verify_booking(date,text,uuid)', 'execute') and has_function_privilege('authenticated', 'public.verify_booking(date,text,uuid)', 'execute')
      and has_function_privilege('service_role', 'public.verify_booking(date,text,uuid)', 'execute'),
  'grants: verify_booking keeps anon, authenticated and service_role (the live guide and messenger-concierge call it)');
select ok(not exists (select 1 from unnest(array['public.guide_client_addr_v1()', 'public.verify_booking_core_v1(date,text,uuid,boolean)', 'public.guide_code_not_yet_v1(text)']::regprocedure[]) f,
                             unnest(array['anon', 'authenticated', 'service_role']) r where has_function_privilege(r, f, 'execute')),
  'grants: the three internal functions run for no client role');
select ok((select count(*) = 2 and bool_and(p.prosecdef and p.proconfig @> array['search_path=""', 'lock_timeout=2s']) from pg_proc p
            where p.pronamespace = 'public'::regnamespace and p.proname in ('guide_code_v1', 'verify_booking')),
  'both doors are security definer with an empty search_path and a 2 s lock_timeout');
select is((select md5(replace(prosrc, E'\r', '')) from pg_proc where oid = 'public.guide_session_v1(date,text,text,uuid)'::regprocedure), '5233ddc1f1233084b8c87ea60794e02f',
  'guide_session_v1 is the body this release was checked against (not replaced)');

-- =============================================================================================================================================
-- 2. Code states (anon; every call has its own device id and no address header, so no limit interferes)
-- =============================================================================================================================================
insert into _t values ('a1', pg_temp.gc('HMZZAC0001', 'zz-a1'));
select is((select v - 'token' from _t where k = 'a1'),
  jsonb_build_object('ok', true, 'state', 'active', 'first_name', 'Zz', 'checkin_date', pg_temp.d(-1), 'checkout_date', pg_temp.d(2), 'checkin_time', null, 'checkout_time', null, 'nights', 3, 'secrets_from', pg_temp.d(-4)),
  'active stay: exactly state, first name, dates, nights and the secrets date (hand-written object)');
select ok((select length(v ->> 'token') = 64 and v ->> 'token' ~ '^[0-9a-f]{64}$' from _t where k = 'a1'), 'active stay: the token is 64 hex characters');
select ok((select count(*) = 1 from public.guide_sessions s where s.token_hash = encode(extensions.digest((select v ->> 'token' from _t where k = 'a1'), 'sha256'), 'hex')
            and s.expires_at = ((pg_temp.d(2) + 2)::timestamp at time zone 'Asia/Manila')),
  'active stay: only the sha256 of the token is stored, and it ends at Manila midnight at the start of check-out + 2 days');
select ok((select t.guest_label = 'Zz' and t.channel = 'airbnb' and t.checkin_date = pg_temp.d(-1) and t.checkout_date = pg_temp.d(2)
             from public.guide_threads t where t.calendar_event_id = 'ca1e0000-0000-4000-8000-000000000001'),
  'active stay: one guide thread on the calendar stay (label Zz, channel airbnb, the stay dates)');
-- the token life is guide_session_v1's life (same stay, same expiry), and the live guide v9.1 path still mints beside it
insert into _t values ('gs1', pg_temp.gs(pg_temp.d(-1), 'Z', 'zz-gs-a1'));
select ok((select v ->> 'ok' = 'true' from _t where k = 'gs1'), 'guide_session_v1 still signs the same stay in (the v9.1 flow)');
select ok((select count(*) = 2 and count(distinct s.expires_at) = 1 and count(distinct s.thread_id) = 1
             from public.guide_sessions s join public.guide_threads t on t.id = s.thread_id where t.calendar_event_id = 'ca1e0000-0000-4000-8000-000000000001'),
  'token life: the code session and the guide_session_v1 session share one thread and one expires_at');
select ok((select pg_temp.run('anon', format('select public.guide_secrets_v1(%L)', v ->> 'token')) ->> 'ok' = 'true' from _t where k = 'a1'),
  'secrets rule: guide_secrets_v1 accepts the code token (same window as a guide_session_v1 token)');
-- far future: a state, no token, no thread, and the date secrets open
insert into _t values ('fu', pg_temp.gc('HMZZFU0001', 'zz-fu'));
select is((select v from _t where k = 'fu'),
  jsonb_build_object('ok', true, 'state', 'active', 'token', null, 'first_name', 'Zz', 'checkin_date', pg_temp.d(10), 'checkout_date', pg_temp.d(12), 'checkin_time', null, 'checkout_time', null, 'nights', 2, 'secrets_from', pg_temp.d(7)),
  'far future (T+10): active with token null and the date secrets open');
select ok(not exists (select 1 from public.guide_threads where calendar_event_id = 'ca1e0000-0000-4000-8000-000000000002')
      and not exists (select 1 from public.guide_sessions s join public.guide_threads t on t.id = s.thread_id where t.calendar_event_id = 'ca1e0000-0000-4000-8000-000000000002'),
  'far future: no thread and no session were created');
select ok(length(pg_temp.gc('HMZZB30001', 'zz-b3') ->> 'token') = 64, 'edge: check-in at T+3 gets a token');
select ok(jsonb_typeof(pg_temp.gc('HMZZB40001', 'zz-b4') -> 'token') = 'null', 'edge: check-in at T+4 gets token null');
select is(pg_temp.gc('HMZZE20001', 'zz-e2'), '{"ok": true, "state": "ended"}'::jsonb, 'edge: check-out at T-2 is ended (the token would already be dead)');
select ok(length(pg_temp.gc('HMZZE10001', 'zz-e1') ->> 'token') = 64, 'edge: check-out at T-1 still gets a token (it lives to the end of T)');
select is(pg_temp.gc('HMZZCX0001', 'zz-cx'), '{"ok": true, "state": "ended"}'::jsonb, 'cancelled reservation: ended, no token');
select is(pg_temp.gc('HMZZCC0001', 'zz-cc'), '{"ok": true, "state": "not_yet"}'::jsonb, 'calendar stay cancelled (moved), reservation still confirmed: not_yet, never a token');
select is(pg_temp.gc('HMZZNL0001', 'zz-nl1'), '{"ok": true, "state": "not_yet"}'::jsonb, 'reservation with no linked calendar stay and a future check-out: not_yet');
select is(pg_temp.gc('HMZZNL0002', 'zz-nl2'), '{"ok": true, "state": "ended"}'::jsonb, 'reservation with no linked calendar stay and a past check-out: ended');
select is(pg_temp.gc('HMZZUN0001', 'zz-un'), '{"ok": true, "state": "not_yet"}'::jsonb, 'unknown well-formed code: the same not_yet answer as a real stay not yet ready');
-- names
insert into _t values ('ph', pg_temp.gc('HMZZPH0001', 'zz-ph'));
select ok((select v ->> 'ok' = 'true' and v ->> 'state' = 'active' and length(v ->> 'token') = 64 and jsonb_typeof(v -> 'first_name') = 'null' from _t where k = 'ph'),
  'placeholder name (Reserved): the code still opens the guide, with no first name');
select is((select guest_label from public.guide_threads where calendar_event_id = 'ca1e0000-0000-4000-8000-00000000000b'), 'Guest', 'placeholder name: the thread label is the plain Guest');
select is(pg_temp.gc('HMZZFB0001', 'zz-fb') ->> 'first_name', 'Zq', 'name fallback: the reservation name is used when the calendar name is empty');
select is(pg_temp.gc('HMZZPR0001', 'zz-pr') ->> 'first_name', 'Zq', 'K1-8: a placeholder calendar name (Reserved) falls back to the reservation name');
select is(pg_temp.gc('HMZZAC0001', 'zz-eq') ->> 'state', 'active', 'K1-6: equal reservation and calendar dates are not refused');
select is(pg_temp.gc('HMZZMV0001', 'zz-mv'), '{"ok": true, "state": "not_yet"}'::jsonb, 'K1-6: the reservation moved later and the calendar still has the old date: not_yet');
select ok(not exists (select 1 from public.guide_threads where calendar_event_id = 'ca1e0000-0000-4000-8000-000000000012'), 'K1-6: and no thread or token was made for the old date');
-- chain: the extension code lands on the head thread, and both codes see the whole stay
insert into _t values ('ch2', pg_temp.gc('HMZZCH0002', 'zz-ch2'));
insert into _t values ('ch1', pg_temp.gc('HMZZCH0001', 'zz-ch1'));
select is((select v - 'token' from _t where k = 'ch2'),
  jsonb_build_object('ok', true, 'state', 'active', 'first_name', 'Zz', 'checkin_date', pg_temp.d(-12), 'checkout_date', pg_temp.d(1), 'checkin_time', null, 'checkout_time', null, 'nights', 13, 'secrets_from', pg_temp.d(-15)),
  'chain: the extension code answers with the whole stay (first check-in, last check-out, 13 nights)');
select is((select v - 'token' from _t where k = 'ch1'), (select v - 'token' from _t where k = 'ch2'), 'chain: the first stay''s code answers the same');
select ok((select count(*) = 1 from public.guide_threads where calendar_event_id = 'ca1e0000-0000-4000-8000-00000000000d')
      and not exists (select 1 from public.guide_threads where calendar_event_id = 'ca1e0000-0000-4000-8000-00000000000e')
      and (select count(*) = 2 from public.guide_sessions s join public.guide_threads t on t.id = s.thread_id where t.calendar_event_id = 'ca1e0000-0000-4000-8000-00000000000d'),
  'chain: one thread on the head stay holds both sessions; the extension has no thread of its own');
-- busy: 20 sessions on the thread in a day
insert into _t values ('bu', pg_temp.gc('HMZZBU0001', 'zz-bu'));
insert into public.guide_sessions(token_hash, thread_id, expires_at)
  select md5('zzbusy' || g) || md5('zzbusy2' || g), (select id from public.guide_threads where calendar_event_id = 'ca1e0000-0000-4000-8000-00000000000f'), now() + interval '1 day' from generate_series(1, 19) g;
select is(pg_temp.gc('HMZZBU0001', 'zz-bu2'), '{"ok": false, "outcome": "busy"}'::jsonb, 'busy: the 21st session of the day is refused');
select is((select count(*) from public.guide_sessions s join public.guide_threads t on t.id = s.thread_id where t.calendar_event_id = 'ca1e0000-0000-4000-8000-00000000000f'), 20::bigint, 'busy: no session was added');
-- the code text
select ok(pg_temp.gc('  hmzzac0001  ', 'zz-cs1') ->> 'state' = 'active' and pg_temp.gc(E'\n\tHmZzAc0001\r\n ', 'zz-cs2') ->> 'state' = 'active', 'code text: case and surrounding spaces, tabs and newlines do not matter');
select ok((select bool_and(pg_temp.gc(c, 'zz-m' || n) = '{"ok": false, "outcome": "not_found"}'::jsonb)
             from unnest(array['HMZZ AC0001', 'HMZZAC000', 'HMZZAC00011', 'XXZZAC0001', 'HMZZ' || chr(197) || 'C0001', repeat('H', 100), '', 'HMZZAC0001' || repeat(' ', 70)]) with ordinality u(c, n)),
  'code text: an interior space, a wrong length or prefix, a non-ASCII letter, a long text or an empty text is not_found');
select is(pg_temp.run('anon', 'select public.guide_code_v1(null, null)'), '{"ok": false, "outcome": "not_found"}'::jsonb, 'null arguments: not_found, no error');
select is(pg_temp.run('anon', 'select public.guide_code_v1(''HMZZAC0001'', null)') ->> 'state', 'active', 'null device with a good code: still answered');
select is(pg_temp.run('authenticated', 'select public.guide_code_v1(''HMZZUN0001'', ''zz-au'')'), '{"ok": true, "state": "not_yet"}'::jsonb, 'authenticated callers get the same answers');
-- p_device and a wrong code never distinguish a guest
select ok((select count(distinct v - 'token') = 1 from (select pg_temp.gc('HMZZAC0001', d) v from unnest(array['zz-dv1', 'a', 'a-very-long-device-' || repeat('x', 200), E'\n']) d) q)
      and pg_temp.gc('HMZZAC0001', null) - 'token' = (select v - 'token' from _t where k = 'a1'),
  'p_device: the answer for a code does not depend on the device id');
select ok(pg_temp.gc('bad', 'Zz Alpha Guest')::text !~ 'Zz|Alpha|Guest' and pg_temp.gc('HMZZUN0001', 'Zz Alpha Guest')::text !~ 'Zz|Alpha|Guest',
  'wrong code: the answer holds no name, whatever the device id says');
select ok(not (pg_temp.gc('HMZZCC0001', 'zz-nn')::text ~ 'Zz'), 'not_yet answers hold no name');

-- =============================================================================================================================================
-- 3. guide_code_v1 limits (the address header decides the client; each block uses its own address)
-- =============================================================================================================================================
select pg_temp.hdr('10.20.1.1');
select is(pg_temp.bad(10), 10, 'limit: ten bad codes from one address are each answered not_found');
select is(pg_temp.gc('HMZZAC0001', 'zz-l1'), '{"ok": false, "outcome": "slow_down"}'::jsonb, 'limit reached: the 11th call, even with a good code and a new device id, is slow_down');
select pg_temp.hdr('10.20.1.2');
select is(pg_temp.gc('HMZZAC0001', 'zz-l1') ->> 'state', 'active', 'limit: another address is not affected');
-- spoofed forwarded-for: only the rightmost entry counts
select pg_temp.hdrx('6.6.6.6, 10.20.2.1');
select is(pg_temp.bad(10), 10, 'spoof: ten bad codes behind a forwarded-for chain');
select pg_temp.hdrx('7.7.7.7, 10.20.2.1');
select is(pg_temp.gc('HMZZAC0001', 'zz-sp'), '{"ok": false, "outcome": "slow_down"}'::jsonb, 'spoof: changing the leftmost forwarded-for entry does not reset the limit');
select pg_temp.hdr('10.20.1.1');
select is(pg_temp.gc('HMZZAC0001', 'zz-sp2'), '{"ok": false, "outcome": "slow_down"}'::jsonb, 'limit: a caller cannot reset it (nothing in the call changes the count)');
select is(pg_temp.run('anon', 'delete from public.guide_auth_attempts')::text ~ '"err"', true, 'limit: anon cannot delete the throttle rows');
-- aging
update public.guide_auth_attempts set at = now() - interval '16 minutes' where client = 'gc:' || md5('ip:10.20.1.1');
select is(pg_temp.gc('HMZZAC0001', 'zz-ag') ->> 'state', 'active', 'aging: after 15 minutes the address is answered again');
-- a good answer writes no row
select pg_temp.hdr('10.20.3.1');
select is((select count(*) from public.guide_auth_attempts where client like '%' || md5('ip:10.20.3.1')), 0::bigint, 'success: nothing recorded before');
select is(pg_temp.gc('HMZZAC0001', 'zz-ok') ->> 'state', 'active', 'success: an active code is answered');
select is((select count(*) from public.guide_auth_attempts where client like '%' || md5('ip:10.20.3.1')), 0::bigint, 'success: and no throttle row was written for it');
-- not_yet counts toward the 10 as well
select pg_temp.hdr('10.20.4.1');
select is(pg_temp.ny(10), 10, 'not_yet: ten unknown codes from one address are answered not_yet');
select is(pg_temp.gc('HMZZUN0001', 'zz-ny'), '{"ok": false, "outcome": "slow_down"}'::jsonb, 'not_yet: the 11th is slow_down');
-- 30 a day on the not_yet path
select pg_temp.hdr('10.20.5.1');
insert into public.guide_auth_attempts(client, tried_date, ok, at) select 'gcy:' || md5('ip:10.20.5.1'), null, false, now() - interval '1 hour' from generate_series(1, 30);
select is(pg_temp.gc('HMZZUN0001', 'zz-d30'), '{"ok": false, "outcome": "slow_down"}'::jsonb, 'day cap: 30 not_yet answers in a day, the next is slow_down');
select is(pg_temp.gc('HMZZAC0001', 'zz-d30') ->> 'state', 'active', 'day cap: it bites only the not_yet path (an active code is answered)');
-- global cap
select pg_temp.hdr('10.20.6.1');
insert into public.guide_auth_attempts(client, tried_date, ok) select 'gc:zzglobal' || g, null, false from generate_series(1, 200) g;
select is(pg_temp.gc('HMZZAC0001', 'zz-gl') ->> 'state', 'active', 'K1-3 shared cap full (200 bad attempts): a real code is still answered');
select is(pg_temp.gc('bad', 'zz-gl2'), '{"ok": false, "outcome": "slow_down"}'::jsonb, 'shared cap full: a malformed code is slow_down');
select is(pg_temp.gc('HMZZUN0001', 'zz-gl3'), '{"ok": false, "outcome": "slow_down"}'::jsonb, 'shared cap full: an unknown code (not_yet path) is slow_down');
select is(pg_temp.gc('HMZZMV0001', 'zz-gl4'), '{"ok": false, "outcome": "slow_down"}'::jsonb, 'shared cap full: the moved-stay not_yet path is slow_down too');
select is(pg_temp.rows('gc%' || md5('ip:10.20.6.1')), 0::bigint, 'shared cap full: nothing was written by the refused calls');
delete from public.guide_auth_attempts where client like 'gc:zzglobal%';
select is(pg_temp.gc('bad', 'zz-gl5'), '{"ok": false, "outcome": "not_found"}'::jsonb, 'shared cap: answered again once the window clears');
-- IPv6: a /64 is one client (S2.4)
select pg_temp.hdr('2001:db8:21:1::1');
select is(pg_temp.bad(10), 10, 'IPv6: ten bad codes from one address');
select pg_temp.hdr('2001:db8:21:1:aaaa:bbbb:cccc:dddd');
select is(pg_temp.gc('HMZZAC0001', 'zz-v6a'), '{"ok": false, "outcome": "slow_down"}'::jsonb, 'IPv6: another address in the same /64 shares the limit');
select pg_temp.hdr('2001:db8:21:2::1');
select is(pg_temp.gc('HMZZAC0001', 'zz-v6b') ->> 'state', 'active', 'IPv6: another /64 is a different client');
-- no address header: the device id is the key
select pg_temp.nohdr();
select is(pg_temp.ny(3), 3, 'no header: calls with different device ids are separate clients');

-- =============================================================================================================================================
-- 4. verify_booking (the live guide v9.1 and messenger-concierge call it)
-- =============================================================================================================================================
select pg_temp.hdr('10.30.1.1');
select is(pg_temp.vb('anon', pg_temp.d(-1)),
  jsonb_build_object('found', true, 'expired', false, 'checkin_date', pg_temp.d(-1), 'checkout_date', pg_temp.d(2), 'nights', 3, 'checkin_time', null, 'checkout_time', null),
  'date only: dates and times, no name (unchanged shape)');
select is(pg_temp.vb('anon', pg_temp.d(-1), 'Z'),
  jsonb_build_object('found', true, 'expired', false, 'match', true, 'first_name', 'Zz', 'last_name', null, 'full_name', null,
    'checkin_date', pg_temp.d(-1), 'checkout_date', pg_temp.d(2), 'nights', 3, 'checkin_time', null, 'checkout_time', null),
  'anon with the first initial: first name only, last and full name null (the leak is closed)');
select is(pg_temp.vb('anon', pg_temp.d(-1), 'a') ->> 'first_name', 'Zz', 'anon with the last initial (lower case): matches, the first name comes back');
select is(pg_temp.vb('authenticated', pg_temp.d(-1), 'Z') -> 'full_name', 'null'::jsonb, 'authenticated: same as anon, no full name');
select is(pg_temp.vb('service_role', pg_temp.d(-1), 'Z'),
  jsonb_build_object('found', true, 'expired', false, 'match', true, 'first_name', 'Zz', 'last_name', 'Alpha', 'full_name', 'Zz Alpha Guest',
    'checkin_date', pg_temp.d(-1), 'checkout_date', pg_temp.d(2), 'nights', 3, 'checkin_time', null, 'checkout_time', null),
  'service_role keeps the names (messenger-concierge and the other servers)');
select is(pg_temp.vb('anon', pg_temp.d(-1), 'Q'),
  jsonb_build_object('found', true, 'expired', false, 'match', false, 'checkin_date', pg_temp.d(-1), 'checkout_date', pg_temp.d(2), 'nights', 3),
  'wrong letter: match false, dates only, no name');
select is(pg_temp.vb('anon', pg_temp.d(-30), 'Z'),
  jsonb_build_object('found', true, 'expired', true, 'checkin_date', pg_temp.d(-30), 'checkout_date', pg_temp.d(-27), 'nights', 3),
  'expired stay: dates only, never a name');
select is(pg_temp.vb('anon', pg_temp.d(40), 'Z'), '{"found": false}'::jsonb, 'no stay on that date: found false');
select is(pg_temp.vb('anon', pg_temp.d(-12)) ->> 'nights', '13', 'date only on a chain: the whole chain (13 nights)');
select is(pg_temp.vb('anon', pg_temp.d(-12)) ->> 'checkout_date', pg_temp.d(1)::text, 'date only on a chain: the last check-out');
-- placeholder names (D-465): a letter proves nothing
select is(pg_temp.vb('anon', pg_temp.d(0), 'Z'),
  jsonb_build_object('found', true, 'expired', false, 'match', true, 'first_name', null, 'last_name', null, 'full_name', null,
    'checkin_date', pg_temp.d(0), 'checkout_date', pg_temp.d(1), 'nights', 1, 'checkin_time', null, 'checkout_time', null),
  'placeholder, anon: match true with no name (the live guide signs in and asks for the name)');
select is(pg_temp.vb('service_role', pg_temp.d(0), 'Z'),
  jsonb_build_object('found', true, 'expired', false, 'match', false, 'checkin_date', pg_temp.d(0), 'checkout_date', pg_temp.d(1), 'nights', 1),
  'placeholder, service_role: match false (a server never treats a letter as proof)');
select is(pg_temp.gs(pg_temp.d(0), 'Z', 'zz-gs-ph') ->> 'reason', 'no_name', 'placeholder: guide_session_v1 still refuses a token (no_name) on the new verify_booking');
-- the v9.1 flow, whole
select pg_temp.hdr('10.30.2.1');
select ok(pg_temp.vb('anon', pg_temp.d(-1)) ->> 'found' = 'true' and pg_temp.vb('anon', pg_temp.d(-1), 'Z') ->> 'match' = 'true' and pg_temp.gs(pg_temp.d(-1), 'Z', 'zz-gs-flow') ->> 'ok' = 'true',
  'live guide v9.1 flow: date, initial, then a session token, all answered');
-- null arguments
select is(pg_temp.run('anon', 'select public.verify_booking(null::date, null)'), '{"found": false}'::jsonb, 'null date and initial: found false, no error');
select is(pg_temp.run('service_role', 'select public.verify_booking(null::date, null)'), '{"found": false}'::jsonb, 'null date and initial, service_role: found false, no error');
-- limits
select pg_temp.hdr('10.30.3.1');
select is(pg_temp.vbn(30, pg_temp.d(-1), null), 30, 'limit: 30 date-only calls from one address are answered');
select is(pg_temp.vb('anon', pg_temp.d(-1)) ->> 'err', 'PT429', 'limit reached: the 31st date-only call raises PT429 (HTTP 429), never found:false (K1-1)');
select is(pg_temp.vb('anon', pg_temp.d(-1)) ? 'found', false, 'limit reached: the answer carries no found key at all');
select is(pg_temp.vb('anon', pg_temp.d(-1), 'Z') ->> 'match', 'true', 'limit: date-only calls do not use up the with-initial allowance');
select pg_temp.hdr('10.30.3.2');
select is(pg_temp.vbn(10, pg_temp.d(-1), 'Q'), 10, 'limit: ten failing initials from one address are answered');
select is(pg_temp.vb('anon', pg_temp.d(-1), 'Z') ->> 'err', 'PT429', 'limit reached: the 11th with-initial call, even with the right letter, raises PT429');
select is(pg_temp.rows('vbf:' || md5('10.30.3.2')), 10::bigint, 'the raise wrote nothing and the ten failed-call rows of the earlier calls persist');
select is(pg_temp.vb('anon', pg_temp.d(-1)) ->> 'found', 'true', 'limit: the failing-initial limit leaves date-only calls alone');
insert into _t values ('gs_rows_before', to_jsonb(pg_temp.rows('ip:10.30.3.2') + pg_temp.rows('vb_:%')));
insert into _t values ('gs_lim', pg_temp.gs(pg_temp.d(-1), 'Z', 'zz-gs-lim'));
select is((select v ->> 'err' from _t where k = 'gs_lim'), 'PT429', 'limit: guide_session_v1 passes the PT429 through (HTTP 429, no no_match answer, no token)');
select is(pg_temp.rows('ip:10.30.3.2') + pg_temp.rows('vb_:%'), (select (v #>> '{}')::bigint from _t where k = 'gs_rows_before'), 'limit: and guide_session_v1 wrote no failed row, nor did the wrapper');
select is(pg_temp.vb('service_role', pg_temp.d(-1), 'Z') ->> 'full_name', 'Zz Alpha Guest', 'limit: service_role is not limited, on the same address');
select is(pg_temp.run('none', format('select public.verify_booking(%L::date, %L)', pg_temp.d(-1), 'Z')) ->> 'full_name', 'Zz Alpha Guest', 'limit: a direct database session (postgres) is not limited either');
select pg_temp.hdr('10.30.3.3');
select is(pg_temp.vbn(15, pg_temp.d(-1), 'Z'), 15, 'limit: matching initials are not counted as failures (a shared Wi-Fi of guests is not locked out)');
-- matching calls: 40 per address (K1-2)
select pg_temp.hdr('10.30.5.1');
select is(pg_temp.vbn(40, pg_temp.d(-1), 'Z'), 40, 'vbo cap: 40 matching calls from one address are answered');
select is(pg_temp.vb('anon', pg_temp.d(-1), 'Z') ->> 'err', 'PT429', 'vbo cap: the 41st matching call raises PT429');
select is(pg_temp.vb('anon', pg_temp.d(-1)) ->> 'found', 'true', 'vbo cap: date-only calls from that address are still answered');
select pg_temp.hdr('10.30.5.2');
select is(pg_temp.vb('anon', pg_temp.d(-1), 'Z') ->> 'match', 'true', 'vbo cap: another address is not affected');
-- global cap
select pg_temp.hdr('10.30.4.1');
insert into public.guide_auth_attempts(client, tried_date, ok) select 'vbd:zzglobal' || g, null, true from generate_series(1, 300) g;
insert into _t values ('gs_rows_g', to_jsonb(pg_temp.rows('ip:10.30.4.1') + pg_temp.rows('vbf:' || md5('10.30.4.1')) + pg_temp.rows('vbo:' || md5('10.30.4.1'))));
select is(pg_temp.vb('anon', pg_temp.d(-1)) ->> 'err', 'PT429', 'global cap: 300 date-only and failed attempts in 15 minutes close the door to anon with PT429');
select is(pg_temp.vb('anon', pg_temp.d(-1), 'Z') ->> 'err', 'PT429', 'global cap: a matching call is refused too (the wrapper cannot know it matches before it looks)');
select is(pg_temp.gs(pg_temp.d(-1), 'Z', 'zz-gs-glob') ->> 'err', 'PT429', 'global cap: guide_session_v1 passes the PT429 through');
select is(pg_temp.rows('ip:10.30.4.1') + pg_temp.rows('vbf:' || md5('10.30.4.1')) + pg_temp.rows('vbo:' || md5('10.30.4.1')), (select (v #>> '{}')::bigint from _t where k = 'gs_rows_g'), 'global cap: no failed row was written by either path');
select is(pg_temp.vb('service_role', pg_temp.d(-1)) ->> 'found', 'true', 'global cap: servers are still answered');
delete from public.guide_auth_attempts where client like 'vbd:zzglobal%';
-- matching calls of other addresses do not count toward the shared cap (K1-2)
insert into public.guide_auth_attempts(client, tried_date, ok) select 'vbo:zzglobalo' || g, null, true from generate_series(1, 300) g;
select is(pg_temp.vb('anon', pg_temp.d(-1), 'Z') ->> 'match', 'true', 'shared cap: 300 matching calls from other addresses do not close the door');
delete from public.guide_auth_attempts where client like 'vbo:zzglobalo%';
select is(pg_temp.vb('anon', pg_temp.d(-1)) ->> 'found', 'true', 'global cap: answered again once the window clears');
-- no address header: one shared bucket
select pg_temp.nohdr();
select is(pg_temp.vbn(30, pg_temp.d(-1), null), 30, 'no header: one shared bucket answers 30 date-only calls');
select is(pg_temp.vb('anon', pg_temp.d(-1)) ->> 'err', 'PT429', 'no header: the 31st raises PT429 (a missing header cannot be used to dodge the limit)');
-- the wrapper has no handler that could turn a limit or a lock timeout into found:false (K1-1)
select ok(not exists (select 1 from pg_proc where oid = 'public.verify_booking(date,text,uuid)'::regprocedure and (prosrc ilike '%lock_not_available%' or prosrc ilike '%exception when%')),
  'verify_booking has no exception handler: a lock timeout surfaces as 55P03 (guide_session_v1 catches it as busy) and is never found:false');
select is((select md5(replace(prosrc, E'\r', '')) from pg_proc where oid = 'public.guide_session_v1(date,text,text,uuid)'::regprocedure), '5233ddc1f1233084b8c87ea60794e02f', 'guide_session_v1 body is still the pinned one after the whole suite');
-- IPv6 /64 and the mapped IPv4 form (S2.4)
select pg_temp.hdr('2001:db8:31:1::1');
select is(pg_temp.vbn(30, pg_temp.d(-1), null), 30, 'IPv6: 30 date-only calls from one address are answered');
select pg_temp.hdr('2001:db8:31:1:aaaa:bbbb:cccc:dddd');
select is(pg_temp.vb('anon', pg_temp.d(-1)) ->> 'err', 'PT429', 'IPv6: another address in the same /64 shares the limit');
select pg_temp.hdr('2001:db8:31:2::1');
select is(pg_temp.vb('anon', pg_temp.d(-1)) ->> 'found', 'true', 'IPv6: another /64 is a different client');
select pg_temp.hdr('::ffff:10.31.0.1');
select is(pg_temp.vbn(30, pg_temp.d(-1), null), 30, 'mapped IPv4: 30 date-only calls');
select pg_temp.hdr('::ffff:10.31.0.2');
select is(pg_temp.vb('anon', pg_temp.d(-1)) ->> 'found', 'true', 'mapped IPv4: a different IPv4 address is a different client (not one shared ::/64)');
select pg_temp.hdr('2001:db8:5:6:7:8:9:a');
select is(public.guide_client_addr_v1(), '2001:db8:5:6::/64', 'the client address of an IPv6 value is its /64');
select pg_temp.hdr('10.1.2.3');
select is(public.guide_client_addr_v1(), '10.1.2.3', 'an IPv4 address stays itself');
select pg_temp.hdr('::ffff:10.1.2.3');
select is(public.guide_client_addr_v1(), '10.1.2.3', 'an IPv4-mapped value becomes the IPv4 address');
select pg_temp.hdr('1:2:3:4:5:6:7:8:9');
select is(public.guide_client_addr_v1(), null, 'a value that looks like an address but is not one is skipped');
select pg_temp.hdrx('6.6.6.6, 1:2:3:4:5:6:7:8:9');
select is(public.guide_client_addr_v1(), null, 'only the rightmost forwarded-for entry is considered (a bad one is not replaced by an earlier one)');

-- =============================================================================================================================================
-- 5. What was stored
-- =============================================================================================================================================
select ok(not exists (select 1 from public.guide_auth_attempts where (left(client, 3) in ('gc:') or left(client, 4) in ('gcy:', 'vbd:', 'vbf:', 'vbo:')) and client !~ '^(gc|gcy|vbd|vbf|vbo):[0-9a-f]{32}$' and client !~ ':zzglobal'),
  'rows: every throttle row of this release holds a 32-hex md5 key, never a raw address or device id');
select ok(not exists (select 1 from public.guide_auth_attempts where client ~ '^(gc|gcy|vbd|vbf|vbo):' and client ~ '10\.(20|30)\.') and exists (select 1 from public.guide_auth_attempts where client ~ '^ip:10\.30\.'),
  'rows: no raw test address appears in a row of this release (guide_session_v1''s own ip: rows are the existing behaviour, not changed)');
select ok(exists (select 1 from public.guide_auth_attempts where client like 'vbf:%') and exists (select 1 from public.guide_auth_attempts where client like 'vbd:%')
      and exists (select 1 from public.guide_auth_attempts where client like 'vbo:%'), 'rows: the three verify_booking kinds were written (date only, failed initial, matched initial)');
select ok(not exists (select 1 from public.guide_auth_attempts where client like 'gc:%' and ok) and not exists (select 1 from public.guide_auth_attempts where client like 'gcy:%' and ok),
  'rows: a guide_code_v1 attempt row is always a failure row');
select ok(not exists (select 1 from public.guide_threads where calendar_event_id::text like 'ca1e0000%' and guest_label !~ '^[A-Za-z]+$'), 'threads: labels written by the code door are first names or Guest only');

select * from finish();
rollback;
