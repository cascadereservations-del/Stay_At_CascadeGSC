-- unit_off_alert_20270223: what did not switch off after the check-out, who sees it, and when its push is due. MADE-UP property and stays only. Inside begin/rollback.
begin;
select plan(45);
create temp table calls(body jsonb);
create temp table stub(ok boolean);
do $$ begin
  if to_regprocedure('net.http_post(text,jsonb,jsonb,jsonb,integer)') is not null or to_regclass('vault.decrypted_secrets') is not null then
    insert into pg_temp.stub values (false); return;
  end if;
  create schema if not exists net;
  create function net.http_post(url text, body jsonb default '{}'::jsonb, params jsonb default '{}'::jsonb, headers jsonb default '{}'::jsonb, timeout_milliseconds integer default 5000)
    returns bigint language plpgsql as $f$ begin insert into pg_temp.calls values (body); return 1; end $f$;
  create schema if not exists vault;
  create table vault.decrypted_secrets(name text, decrypted_secret text);
  insert into vault.decrypted_secrets values ('cascade_cron_shared_secret', 'UR-SYNTHETIC-ONLY');
  insert into pg_temp.stub values (true);
end $$;
insert into public.properties(id, name, is_active) values ('ee900000-0000-4000-8000-0000000000c1', 'Synthetic Off', true);
insert into public.unit_link(property_id, key_sha256) values ('ee900000-0000-4000-8000-0000000000c1', encode(sha256(convert_to(repeat('o', 48), 'UTF8')), 'hex'));
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name) values
  ('ee900000-0000-4000-8000-0000000000c1', 'zz-of-1@test.invalid', 'airbnb', 'confirmed', '2028-03-08', '2028-03-10', 'Zed One'),
  ('ee900000-0000-4000-8000-0000000000c1', 'zz-of-2@test.invalid', 'airbnb', 'confirmed', '2028-03-10', '2028-03-12', 'Yan Two');
create function pg_temp.e(p text) returns bigint language sql as $$ select extract(epoch from p::timestamptz)::bigint $$;
-- the switch-off is at 11:30 on the check-out day; p_off changes its parts
create function pg_temp.j(p_off jsonb default '{}', p_more jsonb default '{}') returns jsonb language sql as $$
  select jsonb_build_object('mode', 'empty', 'guest', false, 'in_at', pg_temp.e('2028-03-08 15:00+08'), 'net', '{"s": "ok", "at": 0}'::jsonb, 'room', '{"t": 26.5}'::jsonb, 'doors', '{"main": {"s": "off", "at": 5}}'::jsonb,
    'off', jsonb_build_object('at', pg_temp.e('2028-03-10 11:30+08'), 'ok', 0, 'bad', 0, 'air_ok', 0, 'air_bad', 0, 'tv', 'off', 'lamp', 'off', 'stove', 'off') || p_off) || p_more $$;
create function pg_temp.o(p_off jsonb default '{}', p_more jsonb default '{}', p_now text default '2028-03-10 11:52+08') returns jsonb language sql as $$ select public.unit_off_v1(pg_temp.j(p_off, p_more), p_now::timestamptz) $$;
create function pg_temp.st(p_role text, p_now text, p_off jsonb default '{}', p_more jsonb default '{}') returns jsonb language plpgsql as $f$ begin
  insert into public.unit_status(property_id, at, status) values ('ee900000-0000-4000-8000-0000000000c1', p_now::timestamptz - interval '30 seconds', pg_temp.j(p_off, p_more))
    on conflict (property_id) do update set at = excluded.at, status = excluded.status;
  return public.unit_status_at_v1('ee900000-0000-4000-8000-0000000000c1', p_role, p_now::timestamptz); end $f$;
create function pg_temp.due(p_now text, p_off jsonb, p_more jsonb default '{}') returns jsonb language plpgsql as $f$ begin
  perform pg_temp.st('cleaner', p_now, p_off, p_more); return public.unit_off_due_v1('ee900000-0000-4000-8000-0000000000c1', p_now::timestamptz); end $f$;
create function pg_temp.tv() returns jsonb language sql as $$ select jsonb_build_object('tv', 'on', 'bad', pg_temp.e('2028-03-10 11:33+08')) $$;

-- the report
select is(pg_temp.o('{}', '{}', '2028-03-10 11:31+08'), jsonb_build_object('at', pg_temp.e('2028-03-10 11:30+08'), 'tv', 'off', 'lamp', 'off', 'stove', 'off', 'on', '[]'::jsonb, 'unknown', '[]'::jsonb, 'air', 'wait', 'air_at', pg_temp.e('2028-03-10 11:50+08'), 'bad_at', null), 'one minute after: plugs off, the aircon is not known yet');
select is(pg_temp.o('{"tv": "on"}', '{}', '2028-03-10 11:31+08')->'on', '[]'::jsonb, 'still on, but Home Assistant still tries: no problem yet');
select is(pg_temp.o(pg_temp.tv())->'on', '["tv"]'::jsonb, 'after 3 minutes: the TV is a problem');
select is((pg_temp.o(pg_temp.tv())->>'bad_at')::bigint, pg_temp.e('2028-03-10 11:33+08'), 'with its time');
select is(pg_temp.o(pg_temp.tv() || '{"tv": "off"}')->'on', '[]'::jsonb, 'switched off by hand later: solved');
select is(pg_temp.o(pg_temp.tv() || '{"tv": "off"}')->'bad_at', 'null'::jsonb, 'and no time');
select is(pg_temp.o(pg_temp.tv() || '{"ok": 5}')->'on', '[]'::jsonb, 'Home Assistant saw all off after it: solved');
select is(pg_temp.o(pg_temp.tv() || '{"lamp": null, "stove": "unavailable"}')->'unknown', '["lamp", "stove"]'::jsonb, 'no signal is not "on"');
select is(pg_temp.o(pg_temp.tv() || '{"stove": "unavailable"}')->'stove', 'null'::jsonb, 'any other word reads as no signal');
select is(pg_temp.o(jsonb_build_object('air_ok', pg_temp.e('2028-03-10 11:44+08')))->>'air', 'ok', 'the room got warmer: aircon off');
select is((pg_temp.o(jsonb_build_object('air_ok', pg_temp.e('2028-03-10 11:44+08')))->>'air_at')::bigint, pg_temp.e('2028-03-10 11:44+08'), 'with its time');
select is(pg_temp.o(jsonb_build_object('air_bad', pg_temp.e('2028-03-10 11:50+08')))->>'air', 'bad', 'still cool after 20 minutes: a problem');
select is(pg_temp.o(jsonb_build_object('air_bad', pg_temp.e('2028-03-10 11:50+08')), '{"room": {"t": 29}}')->>'air', 'ok', 'warm later: solved');
select is(pg_temp.o(jsonb_build_object('air_bad', pg_temp.e('2028-03-10 11:50+08')), '{"room": {"t": null}}')->>'air', 'bad', 'no temperature proves nothing');
select is(pg_temp.o(jsonb_build_object('air_bad', pg_temp.e('2028-03-10 11:50+08')), '{}', '2028-03-10 23:51+08')->'air', 'null'::jsonb, 'after 12 hours nobody knows');
select is(pg_temp.o('{}', '{}', '2028-03-10 11:56+08')->'air', 'null'::jsonb, 'no answer about the aircon after 25 minutes: not known, never "ok"');
select is(pg_temp.o(pg_temp.tv() || jsonb_build_object('air_bad', pg_temp.e('2028-03-10 11:50+08')))->'bad_at', to_jsonb(pg_temp.e('2028-03-10 11:50+08')), 'two problems: the newest time');
select is(pg_temp.o('{}', '{}', '2028-03-12 11:31+08'), null, 'after 48 hours: gone');
select is(pg_temp.o('{}', jsonb_build_object('in_at', pg_temp.e('2028-03-10 11:40+08'))), null, 'a guest came in after the switch-off: gone');
select is(pg_temp.o('{"at": "x"}'), null, 'a word in place of the time: nothing');
select is(pg_temp.o('{"at": 99999999999}'), null, 'a time in the future: nothing');
select is(public.unit_off_v1('{"off": null}', now()), null, 'never switched off: nothing');
select is(public.unit_off_v1('{"off": "x"}', now()), null, 'not an object: nothing');
select is(pg_temp.o('{"bad": "x", "tv": 5}')->'on', '[]'::jsonb, 'bad values break nothing');

-- who sees it, and when
select is(pg_temp.st('cleaner', '2028-03-10 11:52+08', pg_temp.tv())#>'{off,on}', '["tv"]'::jsonb, 'the cleaner sees it in the empty room');
select is(pg_temp.st('owner', '2028-03-10 11:52+08', pg_temp.tv(), '{"mode": "team"}')#>'{off,on}', '["tv"]'::jsonb, 'the owner too, also while the team is in');
select ok(not pg_temp.st('owner', '2028-03-10 11:52+08', pg_temp.tv(), '{"mode": "guest", "guest": true}') ? 'off', 'never in a stay');
select ok(not pg_temp.st('owner', '2028-03-10 11:52+08', pg_temp.tv(), '{"arriving": true}') ? 'off', 'not while somebody arrives');
select ok(not pg_temp.st('owner', '2028-03-10 11:52+08', pg_temp.tv(), '{"mode": "ready"}') ? 'off', 'not when the room is ready: the arrival rules switch things on');
select ok(not pg_temp.st('owner', '2028-03-10 11:52+08', pg_temp.tv(), '{"net": {"s": "offline"}}') ? 'off', 'not without internet');
insert into public.staff_stay_marks(property_id, stay_key, kind, item_key, value, updated_by, updated_at) values ('ee900000-0000-4000-8000-0000000000c1', public.s137_stay_key_v1('zz-of-2@test.invalid'), 'checked_in', 'stay', 'done', gen_random_uuid(), '2028-03-10 11:45+08');
select ok(not pg_temp.st('cleaner', '2028-03-10 11:52+08', pg_temp.tv()) ? 'off', 'not when the next guest is marked as checked in');
delete from public.staff_stay_marks where property_id = 'ee900000-0000-4000-8000-0000000000c1';

-- the push
select is(pg_temp.due('2028-03-10 11:33+08', pg_temp.tv()), jsonb_build_object('at', pg_temp.e('2028-03-10 11:33+08'), 'on', '["tv"]'::jsonb, 'unknown', '[]'::jsonb, 'air', false), 'due at once');
select ok(pg_temp.due('2028-03-10 12:02+08', pg_temp.tv()) is not null and pg_temp.due('2028-03-10 12:03+08', pg_temp.tv()) is null, 'for 30 minutes');
select is(pg_temp.due('2028-03-10 11:34+08', pg_temp.tv() || '{"tv": "off"}'), null, 'solved: no push');
select is(pg_temp.due('2028-03-10 11:51+08', jsonb_build_object('air_bad', pg_temp.e('2028-03-10 11:50+08')))->'air', 'true'::jsonb, 'the aircon alone is due too');
select is(pg_temp.due('2028-03-10 20:05+08', jsonb_build_object('tv', 'on', 'bad', pg_temp.e('2028-03-10 20:01+08'))), null, 'quiet from 8 pm');
select is(pg_temp.due('2028-03-11 05:59+08', jsonb_build_object('tv', 'on', 'bad', pg_temp.e('2028-03-10 20:01+08'))), null, 'until 6 am');
select is(pg_temp.due('2028-03-10 11:33+08', '{}'), null, 'no problem: no push');
select is(pg_temp.due('2028-03-10 11:33+08', pg_temp.tv(), '{"mode": "guest", "guest": true}'), null, 'a guest is in: no push');
delete from public.calendar_events where uid = 'zz-of-2@test.invalid';
select is(pg_temp.due('2028-03-11 06:05+08', jsonb_build_object('tv', 'on', 'bad', pg_temp.e('2028-03-10 20:01+08')))->'at', to_jsonb(pg_temp.e('2028-03-10 20:01+08')), 'the problem of the evening comes at 6 am');
select ok(not has_function_privilege('anon', 'public.unit_off_v1(jsonb,timestamptz)', 'execute') and not has_function_privilege('authenticated', 'public.unit_off_v1(jsonb,timestamptz)', 'execute') and not has_function_privilege('anon', 'public.unit_off_due_v1(uuid,timestamptz)', 'execute')
  and not has_function_privilege('authenticated', 'public.unit_off_due_v1(uuid,timestamptz)', 'execute') and not has_function_privilege('authenticated', 'public.unit_status_at_v1(uuid,text,timestamptz)', 'execute') and not has_function_privilege('authenticated', 'public.unit_ready_push_v1(timestamptz)', 'execute'), 'no client can run them');
create function pg_temp.sends() returns setof text language plpgsql as $t$ begin
  if not (select ok from pg_temp.stub) then return query select * from skip('real pg_net or vault: the send checks run in the rehearsal', 4); return; end if;
  perform pg_temp.st('cleaner', '2028-03-10 11:35+08', pg_temp.tv());
  return query select is(public.unit_ready_push_v1('2028-03-10 11:35+08'), 1, 'one post');
  return query select is((select body from pg_temp.calls), jsonb_build_object('kind', 'unit_off', 'property_id', 'ee900000-0000-4000-8000-0000000000c1', 'at', pg_temp.e('2028-03-10 11:33+08'), 'on', '["tv"]'::jsonb, 'unknown', '[]'::jsonb, 'air', false), 'its exact body');
  delete from pg_temp.calls; insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name, checkin_time) values ('ee900000-0000-4000-8000-0000000000c1', 'zz-of-3@test.invalid', 'airbnb', 'confirmed', '2028-03-20', '2028-03-22', 'Xan Three', '14:00');
  return query select is(public.unit_ready_push_v1('2028-03-20 12:05+08'), 1, 'the ready push still goes');
  return query select is((select body from pg_temp.calls), jsonb_build_object('kind', 'unit_ready', 'property_id', 'ee900000-0000-4000-8000-0000000000c1', 'at', pg_temp.e('2028-03-20 12:00+08')), 'with the same body as before');
end $t$;
select * from pg_temp.sends();
select * from finish();
rollback;
