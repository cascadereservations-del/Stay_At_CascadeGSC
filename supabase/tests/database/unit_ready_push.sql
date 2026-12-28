-- unit_ready_push_20270215: when a reminder is due, what silences it, and the exact post. MADE-UP property only. Inside begin/rollback.
-- net.http_post and the vault are stubbed where the database has neither (rehearsal copy). Where the real pg_net exists (CI) the send checks are skipped.
begin;
select plan(19);
create temp table calls(url text, headers jsonb, body jsonb);
create temp table stub(ok boolean);
do $$ begin
  if to_regprocedure('net.http_post(text,jsonb,jsonb,jsonb,integer)') is not null or to_regclass('vault.decrypted_secrets') is not null then
    insert into pg_temp.stub values (false); return;
  end if;
  create schema if not exists net;
  create function net.http_post(url text, body jsonb default '{}'::jsonb, params jsonb default '{}'::jsonb,
                                headers jsonb default '{}'::jsonb, timeout_milliseconds integer default 5000)
    returns bigint language plpgsql as $f$ begin insert into pg_temp.calls values (url, headers, body); return 1; end $f$;
  create schema if not exists vault;
  create table vault.decrypted_secrets(name text, decrypted_secret text);
  insert into vault.decrypted_secrets values ('cascade_cron_shared_secret', 'UR-SYNTHETIC-ONLY');
  insert into pg_temp.stub values (true);
end $$;
insert into public.properties(id, name, is_active) values ('ee500000-0000-4000-8000-0000000000e1', 'Synthetic Ready', true);
insert into public.unit_link(property_id, key_sha256) values ('ee500000-0000-4000-8000-0000000000e1', encode(sha256(convert_to(repeat('r', 48), 'UTF8')), 'hex'));
insert into public.calendar_events(property_id, uid, source, status, checkin_date, checkout_date, guest_name, checkin_time) values
  ('ee500000-0000-4000-8000-0000000000e1', 'zz-ur-1@test.invalid', 'airbnb', 'confirmed', '2028-03-08', '2028-03-10', 'Zed One', '14:00'),
  ('ee500000-0000-4000-8000-0000000000e1', 'zz-ur-2@test.invalid', 'airbnb', 'confirmed', '2028-03-10', '2028-03-12', 'Yan Two', '14:00'),
  ('ee500000-0000-4000-8000-0000000000e1', 'zz-ur-b@test.invalid', 'airbnb', 'blocked', '2028-03-14', '2028-03-15', null, null);
create function pg_temp.due(p_at text) returns text language sql as
  $$ select to_char(to_timestamp(public.unit_ready_due_v1('ee500000-0000-4000-8000-0000000000e1', p_at::timestamptz)) at time zone 'Asia/Manila', 'DD HH24:MI') $$;
create function pg_temp.mark(p_key text, p_kind text, p_item text) returns void language sql as $$
  delete from public.staff_stay_marks where property_id = 'ee500000-0000-4000-8000-0000000000e1';
  insert into public.staff_stay_marks(property_id, stay_key, kind, item_key, value, updated_by) values ('ee500000-0000-4000-8000-0000000000e1', p_key, p_kind, p_item, 'x', gen_random_uuid()) $$;
create function pg_temp.sensor(p_mode text, p_in text, p_at text default '2028-03-10 14:04+08') returns void language sql as $$
  delete from public.unit_status where property_id = 'ee500000-0000-4000-8000-0000000000e1';
  insert into public.unit_status(property_id, at, status) values ('ee500000-0000-4000-8000-0000000000e1', p_at::timestamptz, jsonb_build_object('mode', p_mode, 'in_at', extract(epoch from p_in::timestamptz)::bigint)) $$;

select ok(not has_function_privilege('anon', 'public.unit_ready_push_v1(timestamptz)', 'execute') and not has_function_privilege('authenticated', 'public.unit_ready_push_v1(timestamptz)', 'execute')
  and not has_function_privilege('anon', 'public.unit_ready_due_v1(uuid,timestamptz)', 'execute') and not has_function_privilege('authenticated', 'public.unit_ready_due_v1(uuid,timestamptz)', 'execute'), 'no client can run them');
select is(pg_temp.due('2028-03-10 11:59+08'), null, 'more than two hours before: nothing');
select is(pg_temp.due('2028-03-10 12:00+08'), '10 12:00', 'two hours before check-in: due');
select is(pg_temp.due('2028-03-10 12:14+08'), '10 12:00', 'the same moment for 15 minutes');
select is(pg_temp.due('2028-03-10 12:15+08'), null, 'then quiet');
select is(pg_temp.due('2028-03-10 14:05+08'), '10 14:00', 'at the check-in time: due again');
select is(pg_temp.due('2028-03-10 14:15+08'), null, 'then no more');
select is(pg_temp.due('2028-03-14 12:05+08'), null, 'a blocked day is no arrival');
select pg_temp.mark('2028-03-10', 'room_ready', '2028-03-10');
select is(pg_temp.due('2028-03-10 12:05+08'), null, 'marked ready: nothing');
select pg_temp.mark('2028-03-07', 'room_ready', '2028-03-07');
select is(pg_temp.due('2028-03-10 12:05+08'), '10 12:00', 'the ready mark of the stay before does not count');
select pg_temp.mark(public.s137_stay_key_v1('zz-ur-2@test.invalid'), 'checked_in', 'stay');
select is(pg_temp.due('2028-03-10 14:05+08'), null, 'Check-in recorded by hand: nothing');
select pg_temp.mark(public.s137_stay_key_v1('zz-ur-1@test.invalid'), 'checked_in', 'stay');
select pg_temp.sensor('guest', '2028-03-10 13:40+08');
select is(pg_temp.due('2028-03-10 14:05+08'), null, 'the sensors saw the guest come in: nothing');
select pg_temp.sensor('guest', '2028-03-10 13:40+08', '2028-03-10 13:50+08');
select is(pg_temp.due('2028-03-10 14:05+08'), '10 14:00', 'an old sensor report proves nothing');
select pg_temp.sensor('guest', '2028-03-10 11:55+08');
select is(pg_temp.due('2028-03-10 14:05+08'), '10 14:00', 'somebody in before 12:00 noon is the guest before');
select pg_temp.sensor('guest', '2028-03-08 15:00+08');
select is(pg_temp.due('2028-03-10 14:05+08'), '10 14:00', 'the check-in of the stay before does not count');

create function pg_temp.sends() returns setof text language plpgsql as $t$ begin
  if not (select ok from pg_temp.stub) then return query select * from skip('real pg_net or vault: the send checks run in the rehearsal', 4); return; end if;
  return query select is(public.unit_ready_push_v1('2028-03-10 12:05+08'), 1, 'one post');
  return query select ok((select url like '%/functions/v1/notify-staff-inbox' and headers->>'x-cascade-cron-secret' = 'UR-SYNTHETIC-ONLY'
    and body = jsonb_build_object('kind', 'unit_ready', 'property_id', 'ee500000-0000-4000-8000-0000000000e1', 'at', extract(epoch from '2028-03-10 12:00+08'::timestamptz)::bigint) from pg_temp.calls), 'url, secret header, exact body: no guest detail');
  return query select is(public.unit_ready_push_v1('2028-03-10 16:00+08'), 0, 'nothing due: no post');
  delete from vault.decrypted_secrets;
  return query select is(public.unit_ready_push_v1('2028-03-10 12:05+08'), 0, 'no secret: no post, no error');
end $t$;
select * from pg_temp.sends();
select * from finish();
rollback;
