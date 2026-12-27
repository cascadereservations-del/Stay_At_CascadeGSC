-- unit_out_push_20270212: one post for a new departure or a new reminder, none otherwise, and unit_sync_v1 never fails. MADE-UP property only. Inside begin/rollback.
-- net.http_post and the vault are stubbed where the database has neither (rehearsal copy). Where the real pg_net exists (CI) the send checks are skipped.
begin;
select plan(30);
create temp table calls(url text, headers jsonb, body jsonb);
create temp table stub(ok boolean);
do $$ begin
  if to_regprocedure('net.http_post(text,jsonb,jsonb,jsonb,integer)') is not null or to_regclass('vault.decrypted_secrets') is not null then
    insert into pg_temp.stub values (false); return;
  end if;
  create schema if not exists net;
  create function net.http_post(url text, body jsonb default '{}'::jsonb, params jsonb default '{}'::jsonb,
                                headers jsonb default '{}'::jsonb, timeout_milliseconds integer default 5000)
    returns bigint language plpgsql as $f$ begin
      if current_setting('uo.fail', true) = 'on' then raise exception 'synthetic pg_net failure'; end if;
      insert into pg_temp.calls values (url, headers, body); return 1;
    end $f$;
  create schema if not exists vault;
  create table vault.decrypted_secrets(name text, decrypted_secret text);
  insert into vault.decrypted_secrets values ('cascade_cron_shared_secret', 'UO-SYNTHETIC-ONLY');
  insert into pg_temp.stub values (true);
end $$;

select ok(not has_function_privilege('anon', 'public.unit_out_push_trg()', 'execute') and not has_function_privilege('authenticated', 'public.unit_out_push_trg()', 'execute'), 'no client can run it');
select ok((select p.prosecdef and 'search_path=""' = any(p.proconfig) from pg_proc p where p.oid = 'public.unit_out_push_trg()'::regprocedure), 'security definer, empty search_path');

insert into public.properties(id, name, is_active) values ('ee500000-0000-4000-8000-0000000000b1', 'Synthetic Out', true);
insert into public.unit_link(property_id, key_sha256) values ('ee500000-0000-4000-8000-0000000000b1', encode(sha256(convert_to(repeat('k', 48), 'UTF8')), 'hex'));
select set_config('request.headers', json_build_object('x-unit-key', repeat('k', 48))::text, true);
create function pg_temp.sync(j jsonb) returns boolean language sql as
  $$ select public.unit_sync_v1(jsonb_build_object('mode', 'guest') || j) ? 'as_of' $$;
create function pg_temp.ago(i interval) returns jsonb language sql as $$ select to_jsonb(floor(extract(epoch from now() - i))::bigint) $$;
create function pg_temp.v(k text, x jsonb) returns jsonb language sql as $$ select jsonb_build_object(k, x) $$;
-- how many posts the change from one report to the next makes
create function pg_temp.posts(p_to jsonb, p_from jsonb default '{"left": 0, "check": 0}') returns integer language plpgsql as $$ begin
  perform pg_temp.sync(p_from);
  delete from pg_temp.calls;
  perform pg_temp.sync(p_to);
  return (select count(*)::int from pg_temp.calls);
end $$;
create function pg_temp.body() returns jsonb language sql as $$ select body from pg_temp.calls $$;
create function pg_temp.tap(i interval) returns void language sql as $$
  delete from public.unit_taps where property_id = 'ee500000-0000-4000-8000-0000000000b1';
  insert into public.unit_taps(property_id, kind, at) values ('ee500000-0000-4000-8000-0000000000b1', 'left', now() - i) $$;

create function pg_temp.sends() returns setof text language plpgsql as $t$
declare p constant text := 'ee500000-0000-4000-8000-0000000000b1'; bad jsonb; n integer := 0; k text;
begin
  if not (select ok from pg_temp.stub) then return query select * from skip('real pg_net or vault: the send checks run in the rehearsal', 28); return; end if;
  delete from public.unit_status where property_id = p::uuid;
  delete from pg_temp.calls;
  perform pg_temp.sync(pg_temp.v('left', pg_temp.ago('1 minute')));
  return query select is((select count(*)::int from pg_temp.calls), 0, 'first report (insert): no post');

  -- departure
  return query select is(pg_temp.posts(pg_temp.v('left', pg_temp.ago('2 minutes'))), 1, 'a new left value: one post');
  return query select ok((select url like '%/functions/v1/notify-staff-inbox' and headers->>'x-cascade-cron-secret' = 'UO-SYNTHETIC-ONLY'
      and body = jsonb_build_object('kind', 'unit_out', 'property_id', p, 'at', pg_temp.ago('2 minutes'), 'early', false) from pg_temp.calls), 'the post: url, secret header, exact body');
  return query select ok(pg_temp.posts(pg_temp.v('left', pg_temp.ago('2 minutes')) || '{"left_early": true}') = 1 and pg_temp.body()->'early' = 'true'::jsonb, 'left_early true: early');
  return query select is(pg_temp.posts(pg_temp.v('left', pg_temp.ago('2 minutes')), pg_temp.v('left', pg_temp.ago('2 minutes'))), 0, 'the same value again: no post');
  return query select is(pg_temp.posts(pg_temp.v('left', pg_temp.ago('11 hours 59 minutes'))), 1, 'left 11 h 59 min back: one post');
  return query select is(pg_temp.posts(pg_temp.v('left', pg_temp.ago('12 hours 1 minute'))) + pg_temp.posts(pg_temp.v('left', pg_temp.ago('-6 minutes'))), 0, 'left too old or in the future: no post');
  return query select is(pg_temp.posts(pg_temp.v('left', pg_temp.ago('11 minutes')), '{}') , 0, 'no left key before, value older than 10 minutes: no post');
  return query select is(pg_temp.posts(pg_temp.v('left', pg_temp.ago('9 minutes')), '{}'), 1, 'no left key before, fresh value: one post');

  -- reminder
  return query select ok(pg_temp.posts(pg_temp.v('check', pg_temp.ago('59 minutes'))) = 1
      and pg_temp.body() = jsonb_build_object('kind', 'unit_check', 'property_id', p, 'at', pg_temp.ago('59 minutes')), 'a new check value: one post, exact body');
  return query select is(pg_temp.posts(pg_temp.v('check', pg_temp.ago('61 minutes'))) + pg_temp.posts(pg_temp.v('check', pg_temp.ago('-6 minutes'))), 0, 'check over 1 hour back or in the future: no post');
  return query select is(pg_temp.posts(pg_temp.v('check', pg_temp.ago('5 minutes')), pg_temp.v('check', pg_temp.ago('5 minutes'))), 0, 'the same check again: no post');
  return query select is(pg_temp.posts(pg_temp.v('check', pg_temp.ago('11 minutes')), '{}'), 0, 'no check key before, value older than 10 minutes: no post');
  return query select is(pg_temp.posts(pg_temp.v('left', pg_temp.ago('1 minute')) || pg_temp.v('check', pg_temp.ago('1 minute'))), 2, 'both new at once: two posts');

  -- a long absence in the stay
  return query select ok(pg_temp.posts(pg_temp.v('away', pg_temp.ago('3 hours')), '{"away": 0}') = 1
      and pg_temp.body() = jsonb_build_object('kind', 'unit_away', 'property_id', p, 'at', pg_temp.ago('3 hours')), 'a new away value: one post, exact body');
  return query select is(pg_temp.posts(pg_temp.v('away', pg_temp.ago('24 hours 1 minute')), '{"away": 0}') + pg_temp.posts(pg_temp.v('away', pg_temp.ago('3 hours')), pg_temp.v('away', pg_temp.ago('3 hours'))), 0, 'away over 24 hours back, or the same again: no post');

  -- order and partial reports
  return query select is(pg_temp.posts(pg_temp.v('left', pg_temp.ago('20 minutes')), pg_temp.v('left', pg_temp.ago('5 minutes'))), 0, 'an older departure after a newer one: no post');
  return query select is(pg_temp.posts(pg_temp.v('left', pg_temp.ago('5 minutes')), pg_temp.v('left', pg_temp.ago('20 minutes'))), 1, 'a newer departure: one post');
  return query select is(pg_temp.posts(pg_temp.v('left', pg_temp.ago('5 minutes')) || '{"left_early": false}', pg_temp.v('left', pg_temp.ago('5 minutes')) || '{"left_early": true}'), 0, 'only left_early changes: no post');
  return query select is(pg_temp.posts('{"mode": "unsure"}', pg_temp.v('left', pg_temp.ago('5 minutes')) || pg_temp.v('check', pg_temp.ago('5 minutes'))), 0, 'the fields are missing in the next report: no post');

  -- bad values, under each key: absent, null, zero, negative, text, digits as text, float, huge, object
  foreach k in array array['left', 'check', 'away'] loop
    foreach bad in array array['null', '0', '-5', '"soon"', '"1800000000"', '1800000000.5', '99999999999999999999', '{}', 'true']::jsonb[] loop
      n := n + pg_temp.posts(pg_temp.v(k, bad)) + pg_temp.posts('{}');
    end loop;
  end loop;
  return query select is(n, 0, 'missing or bad values: no post, no error');

  -- failures never reach the sync
  perform set_config('uo.fail', 'on', true);
  return query select ok(pg_temp.sync('{"left": 0}') and pg_temp.sync(pg_temp.v('left', pg_temp.ago('1 minute'))), 'net.http_post raises: the sync still answers');
  perform set_config('uo.fail', 'off', true);

  -- taps
  perform pg_temp.tap('1 minute');
  return query select is(pg_temp.posts(pg_temp.v('left', pg_temp.ago('2 minutes'))), 0, 'staff tapped after the departure: no post');
  perform pg_temp.tap('2 hours');
  return query select is(pg_temp.posts(pg_temp.v('left', pg_temp.ago('1 minute'))), 1, 'a tap from before the departure: one post');
  return query select is(pg_temp.posts(pg_temp.v('check', pg_temp.ago('1 minute'))), 0, 'reminder, tap 2 hours ago: no post');
  perform pg_temp.tap('13 hours');
  return query select is(pg_temp.posts(pg_temp.v('check', pg_temp.ago('1 minute'))), 1, 'reminder, tap 13 hours ago: one post');
  perform pg_temp.tap('1 minute');
  update public.unit_taps set undone_at = now() where property_id = p::uuid;

  alter table vault.decrypted_secrets rename to gone;
  return query select ok(pg_temp.posts(pg_temp.v('left', pg_temp.ago('1 minute'))) = 0, 'no vault: no post, the sync still answers');
  alter table vault.gone rename to decrypted_secrets;
  drop function net.http_post(text, jsonb, jsonb, jsonb, integer);
  return query select ok(pg_temp.sync('{"left": 0}') and pg_temp.sync(pg_temp.v('left', pg_temp.ago('1 minute'))), 'no net.http_post: the sync still answers');
end $t$;
select * from pg_temp.sends();
select * from finish();
rollback;
