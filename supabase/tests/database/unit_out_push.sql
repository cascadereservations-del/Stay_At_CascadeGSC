-- unit_out_push_20270212: one post when the unit turns empty, none otherwise, and unit_sync_v1 never fails. MADE-UP property only. Inside begin/rollback.
-- net.http_post and the vault are stubbed where the database has neither (rehearsal copy). Where the real pg_net exists (CI) the send checks are skipped.
begin;
select plan(15);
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
create function pg_temp.sync(p_mode text, p_since jsonb) returns boolean language sql as
  $$ select public.unit_sync_v1(jsonb_build_object('mode', p_mode, 'since', p_since)) ? 'as_of' $$;
create function pg_temp.ago(i interval) returns jsonb language sql as $$ select to_jsonb(floor(extract(epoch from now() - i))::bigint) $$;
-- how many posts the change from one mode to the next makes
create function pg_temp.posts(p_from text, p_to text, p_since jsonb) returns integer language plpgsql as $$ begin
  perform pg_temp.sync(p_from, pg_temp.ago('1 minute'));
  delete from pg_temp.calls;
  perform pg_temp.sync(p_to, p_since);
  return (select count(*)::int from pg_temp.calls);
end $$;

create function pg_temp.sends() returns setof text language plpgsql as $t$ begin
  if not (select ok from pg_temp.stub) then return query select * from skip('real pg_net or vault: the send checks run in the rehearsal', 13); return; end if;
  perform pg_temp.sync('empty', pg_temp.ago('1 minute'));
  return query select is((select count(*)::int from pg_temp.calls), 0, 'first report (insert): no post');
  return query select is(pg_temp.posts('guest', 'empty', pg_temp.ago('2 minutes')), 1, 'guest to empty: one post');
  return query select ok((select url like '%/functions/v1/notify-staff-inbox' and headers->>'x-cascade-cron-secret' = 'UO-SYNTHETIC-ONLY'
      and body = jsonb_build_object('kind', 'unit_out', 'property_id', 'ee500000-0000-4000-8000-0000000000b1', 'at', pg_temp.ago('2 minutes')) from pg_temp.calls), 'the post: url, secret header, exact body');
  return query select is(pg_temp.posts('empty', 'empty', pg_temp.ago('2 minutes')), 0, 'empty to empty: no post');
  return query select is(pg_temp.posts('unsure', 'empty', pg_temp.ago('12 hours 1 minute')), 0, 'unsure to empty, since 12 h 1 min old: no post');
  return query select is(pg_temp.posts('unsure', 'empty', pg_temp.ago('11 hours 59 minutes')), 1, 'since 11 h 59 min old: one post');
  return query select is(pg_temp.posts('guest', 'empty', pg_temp.ago('-6 minutes')), 0, 'since in the future: no post');
  return query select is(pg_temp.posts('guest', 'empty', '"soon"') + pg_temp.posts('guest', 'empty', '1.5') + pg_temp.posts('guest', 'empty', 'null') + pg_temp.posts('guest', 'empty', '99999999999999999999'), 0, 'bad since: no post, no error');
  perform set_config('uo.fail', 'on', true);
  return query select ok(pg_temp.sync('guest', pg_temp.ago('1 minute')) and pg_temp.sync('empty', pg_temp.ago('1 minute')), 'net.http_post raises: the sync still answers');
  perform set_config('uo.fail', 'off', true);
  insert into public.unit_taps(property_id, kind) values ('ee500000-0000-4000-8000-0000000000b1', 'left');
  return query select is(pg_temp.posts('guest', 'empty', pg_temp.ago('1 minute')), 0, 'staff tapped left: no post');
  update public.unit_taps set at = now() - interval '2 hours' where property_id = 'ee500000-0000-4000-8000-0000000000b1';
  return query select is(pg_temp.posts('guest', 'empty', pg_temp.ago('1 minute')), 0, 'a tap 2 hours ago: still no post');
  update public.unit_taps set undone_at = now() where property_id = 'ee500000-0000-4000-8000-0000000000b1';
  alter table vault.decrypted_secrets rename to gone;
  return query select ok(pg_temp.posts('guest', 'empty', pg_temp.ago('1 minute')) = 0 and pg_temp.sync('empty', pg_temp.ago('1 minute')), 'no vault: no post, the sync still answers');
  alter table vault.gone rename to decrypted_secrets;
  drop function net.http_post(text, jsonb, jsonb, jsonb, integer);
  return query select ok(pg_temp.sync('guest', pg_temp.ago('1 minute')) and pg_temp.sync('empty', pg_temp.ago('1 minute')), 'no net.http_post: the sync still answers');
end $t$;
select * from pg_temp.sends();
select * from finish();
rollback;
