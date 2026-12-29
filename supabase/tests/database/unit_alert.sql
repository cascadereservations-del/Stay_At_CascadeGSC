-- unit_alert_20270226: one post for an alert with the key of the unit, none otherwise. MADE-UP property only. Inside begin/rollback.
-- net.http_post and the vault are stubbed where the database has neither (rehearsal copy). Where the real pg_net exists (CI) the send checks are skipped.
begin;
select plan(11);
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
  insert into vault.decrypted_secrets values ('cascade_cron_shared_secret', 'UA-SYNTHETIC-ONLY');
  insert into pg_temp.stub values (true);
end $$;

select ok(has_function_privilege('anon', 'public.unit_alert_v1(jsonb)', 'execute') and not has_function_privilege('authenticated', 'public.unit_alert_v1(jsonb)', 'execute'), 'only the public key role can call it, as unit_sync_v1');
select ok((select p.prosecdef and 'search_path=""' = any(p.proconfig) from pg_proc p where p.oid = 'public.unit_alert_v1(jsonb)'::regprocedure), 'security definer, empty search_path');

insert into public.properties(id, name, is_active) values ('ee500000-0000-4000-8000-0000000000c1', 'Synthetic Alert', true);
insert into public.unit_link(property_id, key_sha256) values ('ee500000-0000-4000-8000-0000000000c1', encode(sha256(convert_to(repeat('a', 48), 'UTF8')), 'hex'));
create function pg_temp.key(k text) returns text language sql as $$ select set_config('request.headers', json_build_object('x-unit-key', k)::text, true) $$;
create function pg_temp.good() returns jsonb language sql as $$ select '{"at": 1798522708, "code": "still_on", "things": ["tv", "stove"], "name": "x"}'::jsonb $$;

select set_config('request.headers', '', true);
select throws_ok('select public.unit_alert_v1(pg_temp.good())', '42501', 'not_authorized', 'no key: refused');
select pg_temp.key(repeat('b', 48));
select throws_ok('select public.unit_alert_v1(pg_temp.good())', '42501', 'not_authorized', 'a wrong key: refused');
select pg_temp.key(repeat('a', 48));
select throws_ok('select public.unit_alert_v1(null)', '22023', 'bad_alert', 'no alert: refused');
select throws_ok($$ select public.unit_alert_v1(pg_temp.good() || '{"at": "soon"}') $$, '22023', 'bad_alert', 'a bad time: refused');
select throws_ok($$ select public.unit_alert_v1(pg_temp.good() || '{"code": "Free text here"}') $$, '22023', 'bad_alert', 'text in place of a code: refused');
select throws_ok($$ select public.unit_alert_v1(pg_temp.good() || '{"things": "tv"}') $$, '22023', 'bad_alert', 'things is not a list: refused');

create function pg_temp.sends() returns setof text language plpgsql as $t$
begin
  if not (select ok from pg_temp.stub) then return query select * from skip('real pg_net or vault: the send checks run in the rehearsal', 3); return; end if;
  return query select is((select count(*)::int from pg_temp.calls), 0, 'a refused call sends nothing');
  return query select is(public.unit_alert_v1(pg_temp.good()), '{"ok": true}'::jsonb, 'a good call answers ok');
  return query select ok((select count(*) = 1 and bool_and(url like '%/functions/v1/notify-staff-inbox' and headers->>'x-cascade-cron-secret' = 'UA-SYNTHETIC-ONLY'
      and body = '{"kind": "unit_alert", "property_id": "ee500000-0000-4000-8000-0000000000c1", "at": 1798522708, "code": "still_on", "things": ["tv", "stove"]}'::jsonb) from pg_temp.calls),
    'one post, exact body, nothing else carried');
end $t$;
select * from pg_temp.sends();
select * from finish();
rollback;
