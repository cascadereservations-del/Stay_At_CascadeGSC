-- Release cassy_lessons_20261215: the Cassy learning loop. Capture (service role), the staff RPCs (active owner or admin), the weekly counts and the 180-day
-- retention. Synthetic, invented data only (public repo). Everything rolls back.
--   users  f1 owner  f2 admin  f3 finance  f4 cleaner  f5 disabled owner  f6 signed in with no staff profile
begin;
select plan(125);

grant usage on schema public to anon, authenticated, service_role;

insert into auth.users(id, raw_app_meta_data)
select ('ca550000-0000-4000-8000-0000000000f' || i)::uuid, jsonb_build_object('display_name', n)
  from (values (1, 'Demo Owner'), (2, 'Demo Admin'), (3, 'Demo Finance'), (4, 'Demo Cleaner'), (5, 'Demo Gone'), (6, 'Demo Stranger')) u(i, n);
insert into public.staff_access_profiles(user_id, role, disabled_at)
select ('ca550000-0000-4000-8000-0000000000f' || i)::uuid, r, case when i = 5 then now() end
  from (values (1, 'owner'), (2, 'admin'), (3, 'finance'), (4, 'cleaner'), (5, 'owner')) u(i, r);

create function pg_temp.claims(p_user integer) returns text language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', 'ca550000-0000-4000-8000-0000000000f' || p_user, 'role', 'authenticated',
                    'aal', 'aal1', 'iat', extract(epoch from now())::bigint)::text, true)
$$;
create function pg_temp.decide(p_id uuid, p_decision text, p_topic text default null, p_title text default null, p_body text default null,
                               p_tier text default null, p_keywords text[] default null, p_user integer default 1) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.claims(p_user);
  set local role authenticated;
  r := public.cassy_lesson_decide(p_id, p_decision, p_topic, p_title, p_body, p_tier, p_keywords);
  reset role;
  return r;
end $f$;
create function pg_temp.list() returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.claims(1);
  set local role authenticated;
  r := public.cassy_lessons_list();
  reset role;
  return r;
end $f$;
create function pg_temp.learning(p boolean) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  perform pg_temp.claims(2);
  set local role authenticated;
  r := public.cassy_learning_set(p);
  reset role;
  return r;
end $f$;
create function pg_temp.cap(p_psid text, p_host text default 'Demo host reply') returns uuid language plpgsql as $f$
declare r uuid;
begin
  set local role service_role;
  r := public.cassy_lesson_capture_v1(p_psid, 'Demo guest question', 'Demo bot reply', p_host);
  reset role;
  return r;
end $f$;
-- a lesson put straight in, for a chosen status and age
create function pg_temp.lesson(p_n integer, p_status text default 'new', p_at timestamptz default now()) returns uuid language sql as $$
  insert into public.cassy_lessons(id, created_at, psid, source, host_text, status)
  values (md5('cassy-test-' || p_n)::uuid, p_at, 'demo-thread-' || p_n, 'takeover', 'Demo host reply ' || p_n, p_status) returning id
$$;
create function pg_temp.l(p_n integer) returns uuid language sql immutable as $$ select md5('cassy-test-' || p_n)::uuid $$;
create function pg_temp.fact(p_topic text) returns jsonb language sql as $$
  select to_jsonb(f) - 'updated_at' - 'updated_by' from public.house_facts f where f.topic = p_topic
$$;

delete from public.cassy_lessons;

-- 1. shape and grants ----------------------------------------------------------------------------------------------------------------------------
select ok((select relrowsecurity from pg_class where oid = 'public.cassy_lessons'::regclass)
          and not exists (select 1 from pg_policy where polrelid = 'public.cassy_lessons'::regclass), 'RLS is on with no policy');
select ok(not has_table_privilege('anon', 'public.cassy_lessons', 'select, insert, update, delete, truncate')
          and not has_table_privilege('authenticated', 'public.cassy_lessons', 'select, insert, update, delete, truncate'), 'anon and authenticated hold no table privilege');
set local role anon;
select throws_ok($$select 1 from public.cassy_lessons$$, '42501', null, 'anon select is refused');
select throws_ok($$insert into public.cassy_lessons(psid, source) values ('x', 'flag')$$, '42501', null, 'anon insert is refused');
reset role;
select pg_temp.claims(1);
set local role authenticated;
select throws_ok($$select 1 from public.cassy_lessons$$, '42501', null, 'even an owner cannot read the table directly');
select throws_ok($$insert into public.cassy_lessons(psid, source) values ('x', 'flag')$$, '42501', null, 'even an owner cannot insert directly');
select throws_ok($$update public.cassy_lessons set status = 'bug'$$, '42501', null, 'even an owner cannot update directly');
select throws_ok($$select public.cassy_lesson_capture_v1('x', 'g', 'b', 'h')$$, '42501', null, 'a signed-in user cannot capture');
reset role;
select is((select string_agg(p.proname || '=' || concat_ws('+', case when has_function_privilege('anon', p.oid, 'execute') then 'anon' end,
             case when has_function_privilege('authenticated', p.oid, 'execute') then 'auth' end,
             case when has_function_privilege('service_role', p.oid, 'execute') then 'service' end), ',' order by p.proname collate "C")
            from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('cassy_lesson_capture_v1', 'cassy_lessons_list', 'cassy_lesson_decide',
             'cassy_learning_set', 's_cassy_text_blocked_v1', 'cassy_week_v1', 'guest_retention_nightly_v1')),
  'cassy_learning_set=auth,cassy_lesson_capture_v1=service,cassy_lesson_decide=auth,cassy_lessons_list=auth,cassy_week_v1=service,guest_retention_nightly_v1=,s_cassy_text_blocked_v1=',
  'each function is callable by exactly the intended role');
select is((select count(*)::int from pg_proc where oid in ('public.cassy_lesson_capture_v1(text,text,text,text,text[])'::regprocedure, 'public.cassy_lessons_list()'::regprocedure,
             'public.cassy_lesson_decide(uuid,text,text,text,text,text,text[])'::regprocedure, 'public.cassy_learning_set(boolean)'::regprocedure,
             'public.guest_retention_nightly_v1()'::regprocedure) and prosecdef and proconfig = array['search_path=""']), 5, 'security definer with an empty search_path');
select is((select value from public.app_settings where key = 'cassy_learning'), '{"capture": true}'::jsonb, 'the switch is seeded on');

set local role anon;
select throws_ok($$select public.cassy_lessons_list()$$, '42501', null, 'anon cannot list');
select throws_ok($$select public.cassy_lesson_decide(gen_random_uuid(), 'bug')$$, '42501', null, 'anon cannot decide');
select throws_ok($$select public.cassy_learning_set(false)$$, '42501', null, 'anon cannot switch');
reset role;
create function pg_temp.refused(p_user integer) returns integer language plpgsql as $f$
declare v_n integer := 0; v_sql text;
begin
  perform pg_temp.claims(p_user);
  foreach v_sql in array array['select public.cassy_lessons_list()', 'select public.cassy_lesson_decide(gen_random_uuid(), ''bug'')', 'select public.cassy_learning_set(false)'] loop
    begin
      set local role authenticated;
      execute v_sql;
    exception when insufficient_privilege then v_n := v_n + 1;
    end;
    reset role;
  end loop;
  return v_n;
end $f$;
select is(pg_temp.refused(3), 3, 'finance is refused all three staff RPCs');
select is(pg_temp.refused(4), 3, 'a cleaner is refused all three');
select is(pg_temp.refused(5), 3, 'a disabled owner is refused all three');
select is(pg_temp.refused(6), 3, 'a signed-in user with no staff profile is refused all three');

-- 2. capture -------------------------------------------------------------------------------------------------------------------------------------
select is(pg_temp.learning(false), '{"ok": true, "capture": false}'::jsonb, 'an admin switches capture off');
-- a read-back in the same statement as the call would see the old snapshot, so each call and its read-back are separate statements
select is(pg_temp.cap('demo-a'), null::uuid, 'off: capture returns null');
select is((select count(*)::int from public.cassy_lessons), 0, 'off: nothing written');
delete from public.app_settings where key = 'cassy_learning';
select is(pg_temp.cap('demo-a'), null::uuid, 'no switch row means off');
select is((select count(*)::int from public.cassy_lessons), 0, 'no switch row: nothing written');
select is(pg_temp.learning(true) ->> 'capture', 'true', 'switching on creates the row again');
select ok(pg_temp.cap('demo-a', E' \n ') is null and pg_temp.cap('demo-a', null) is null and pg_temp.cap('  ') is null, 'blank host text or blank thread: null');
select is((select count(*)::int from public.cassy_lessons), 0, 'blank input: nothing written');
create temp table c_first as select public.cassy_lesson_capture_v1('demo-a', repeat('g', 301), repeat('b', 701), repeat('h', 601), array['reask', 'repeat']) as id;
select is((select concat_ws('/', char_length(guest_text), char_length(bot_text), char_length(host_text), source, status, array_to_string(flags, '+'))
             from public.cassy_lessons where id = (select id from c_first)), '300/700/600/takeover/new/reask+repeat', 'stored as a new takeover, cut to 300/700/600');
select is(pg_temp.cap('demo-a'), null::uuid, 'one lesson per thread per day');
select is((select count(*)::int from public.cassy_lessons where psid = 'demo-a'), 1, 'still one row for the thread');
-- the day is the Manila day: 00:30 today blocks, 23:30 yesterday does not
insert into public.cassy_lessons(created_at, psid, source, status) values
  (((now() at time zone 'Asia/Manila')::date + time '00:30') at time zone 'Asia/Manila', 'demo-early', 'flag', 'bug'),
  (((now() at time zone 'Asia/Manila')::date - 1 + time '23:30') at time zone 'Asia/Manila', 'demo-late', 'takeover', 'new');
select ok(pg_temp.cap('demo-early') is null, 'a lesson at 00:30 Manila today blocks, even a decided one');
select ok(pg_temp.cap('demo-late') is not null, 'a lesson at 23:30 Manila yesterday does not block');

delete from public.cassy_lessons;
select pg_temp.lesson(i, 'new', now() - make_interval(days => 50 - i)) from generate_series(1, 40) i;  -- lesson 1 is the oldest
select pg_temp.lesson(100, 'bug', now() - interval '100 days');
create temp table c_cap as select pg_temp.cap('demo-cap') as id;
select is((select count(*)::int from public.cassy_lessons where status = 'new'), 40, 'never more than 40 new rows');
select ok(not exists (select 1 from public.cassy_lessons where id = pg_temp.l(1)) and exists (select 1 from public.cassy_lessons where id = pg_temp.l(2))
          and exists (select 1 from public.cassy_lessons where id = (select id from c_cap)), 'the oldest new row went, the next oldest and the new one stay');
select ok(exists (select 1 from public.cassy_lessons where id = pg_temp.l(100)), 'a decided row is never rolled off, however old');

-- 3. what a fact may not hold --------------------------------------------------------------------------------------------------------------------
select is((select coalesce(string_agg(t, ' / '), '') from unnest(array['The code is 0000', 'Call 0000-123-4567', 'Ask for the PIN', 'your passcode', 'Password: demo', 'two passwords',
             'PHP 800 and key 0000', '0000 PHP 800', 'room 12345', '0000, pesos aside']) t where public.s_cassy_text_blocked_v1(t) is not true), '', 'digit runs and the secret words are blocked');
-- one assertion per way round the first version of this check
select ok(public.s_cassy_text_blocked_v1('Door code 12 34'), 'split by a space');
select ok(public.s_cassy_text_blocked_v1('The door is 4-8-1-5'), 'split by dashes');
select ok(public.s_cassy_text_blocked_v1('The door is 4.8.1.5'), 'split by dots');
select ok(public.s_cassy_text_blocked_v1('The door is 48/15'), 'split by a slash');
select ok(public.s_cassy_text_blocked_v1(U&'The door is 48\201315'), 'split by a long dash');
select ok(public.s_cassy_text_blocked_v1('Your pincode comes later'), 'pincode');
select ok(public.s_cassy_text_blocked_v1('Your PIN-code comes later'), 'pin-code');
select ok(public.s_cassy_text_blocked_v1('Your P.I.N. comes later'), 'p.i.n');
select ok(public.s_cassy_text_blocked_v1('The passwd is on the card'), 'passwd');
select ok(public.s_cassy_text_blocked_v1('Both passcodes work'), 'passcodes');
select ok(public.s_cassy_text_blocked_v1(U&'Key \20B14815'), 'a peso sign does not hide 4 digits');
select ok(public.s_cassy_text_blocked_v1('PHP 4815'), 'PHP does not hide 4 digits');
select ok(public.s_cassy_text_blocked_v1('4815 pesos'), 'pesos does not hide 4 digits');
select ok(public.s_cassy_text_blocked_v1('PHP 48 15'), 'PHP does not hide a split code');
select ok(public.s_cassy_text_blocked_v1('4 815 pesos'), 'pesos does not hide a split code');
select ok(public.s_cassy_text_blocked_v1(U&'\20B14-8-1-5'), 'nor a dashed one');
select is((select coalesce(string_agg(t, ' / '), '') from unnest(array['PHP 800', 'PHP 1,691', 'A PHP 1,000 fee', 'PHP 800, 2 guests', 'php1,500.50 total', 'PHP 800.00 only',
             U&'\20B12,500 deposit', '1,500 pesos each', '800.00 pesos', 'Spin cycle takes 45 minutes', 'Check-in is 2:00 PM, 300 W, call 911', '{{WIFI_PASSWORD}}'])
             t where public.s_cassy_text_blocked_v1(t) is not false), '', 'ordinary peso amounts and ordinary text pass');

-- the capture backstop: what the caller failed to mask is not stored
delete from public.cassy_lessons;
create temp table c_mask as select public.cassy_lesson_capture_v1('demo-m1', 'What is the door code? I booked for 2026.', 'Staff will send it. Rate is PHP 1691.', 'Door code 12 34') as id;
select is((select concat_ws('|', guest_text, bot_text, host_text) from public.cassy_lessons where id = (select id from c_mask)),
  'What is the door code? I booked for 2026.|Staff will send it. Rate is PHP 1691.|[access details, not stored]',
  'a code in host text is withheld; guest and bot text with no secret word and no code beside "code" are kept');
create temp table c_mask2 as select public.cassy_lesson_capture_v1('demo-m2', 'my password is demo', 'The door code is 48 15.', 'Sent it by text, thank you') as id;
select is((select concat_ws('|', guest_text, bot_text, host_text) from public.cassy_lessons where id = (select id from c_mask2)),
  '[access details, not stored]|[access details, not stored]|Sent it by text, thank you', 'a secret word, or a code beside "code", withholds guest and bot text');
create temp table c_mask3 as select public.cassy_lesson_capture_v1('demo-m3', '4815 is the code', repeat('x', 700) || ' PIN', repeat('y', 600) || ' 4815') as id;
select is((select concat_ws('|', guest_text, bot_text, host_text) from public.cassy_lessons where id = (select id from c_mask3)),
  '[access details, not stored]|[access details, not stored]|[access details, not stored]', 'the whole text is judged, before the cut; the code may come first');

-- 4. teach, restore, retire ----------------------------------------------------------------------------------------------------------------------
delete from public.cassy_lessons;
select pg_temp.lesson(i) from generate_series(1, 9) i;
create temp table c_aircon as select pg_temp.fact('aircon') as f;

select is(pg_temp.decide(pg_temp.l(1), 'teach', 'zz-demo-topic', 'Demo extra towels', 'Extra towels are a message away.'),
  '{"ok": true, "status": "taught", "topic": "zz-demo-topic"}'::jsonb, 'teach a new topic');
select is(pg_temp.fact('zz-demo-topic'), '{"topic": "zz-demo-topic", "title": "Demo extra towels", "body": "Extra towels are a message away.", "keywords": ["demo", "extra", "towels"], "tier": "staff", "is_active": true}'::jsonb,
  'a new topic: narrowest tier, keywords from the title, active');
select ok((select status = 'taught' and topic = 'zz-demo-topic' and prev is null and decided_by = 'Demo Owner' and decided_at is not null from public.cassy_lessons where id = pg_temp.l(1))
          and (select updated_by = 'Demo Owner' from public.house_facts where topic = 'zz-demo-topic'), 'the lesson is taught, prev is null, the actor comes from the session');
select is(pg_temp.decide(pg_temp.l(1), 'teach', 'zz-demo-topic', null, 'Again.') ->> 'reason', 'already_taught', 'a live teach cannot be taught over');
select is(pg_temp.decide(pg_temp.l(1), 'not_a_lesson') ->> 'reason', 'already_taught', 'a taught row never becomes deletable');

select is(pg_temp.decide(pg_temp.l(2), 'teach', 'zz-demo-topic', null, 'Second wording.', 'public', array[' Towel ', 'towel', 'tuwalya'], 2) ->> 'ok', 'true', 'a second lesson edits the same topic');
select is((select decided_by || '|' || (prev ->> 'body') || '|' || (prev ->> 'tier') from public.cassy_lessons where id = pg_temp.l(2)), 'Demo Admin|Extra towels are a message away.|staff', 'prev holds the replaced row');
select is(pg_temp.fact('zz-demo-topic'), '{"topic": "zz-demo-topic", "title": "Demo extra towels", "body": "Second wording.", "keywords": ["towel", "tuwalya"], "tier": "public", "is_active": true}'::jsonb,
  'title kept, keywords cleaned, body and tier changed');
select is(pg_temp.decide(pg_temp.l(1), 'restore') ->> 'reason', 'not_latest', 'an older teach cannot be restored over a newer one');
select is((select f ->> 'restore_id' from jsonb_array_elements(pg_temp.list() -> 'facts') f where f ->> 'topic' = 'zz-demo-topic'), pg_temp.l(2)::text, 'the list names the lesson that restore accepts');
select is(pg_temp.decide(pg_temp.l(2), 'restore') ->> 'ok', 'true', 'restore the newest');
select is(pg_temp.fact('zz-demo-topic') ->> 'body' || '|' || (pg_temp.fact('zz-demo-topic') ->> 'tier'), 'Extra towels are a message away.|staff', 'the row it replaced is back');
select is(pg_temp.decide(pg_temp.l(2), 'restore') ->> 'reason', 'already_restored', 'a restore happens once');
select is(pg_temp.decide(pg_temp.l(1), 'restore') ->> 'ok', 'true', 'then the first teach can be undone');
select is(pg_temp.fact('zz-demo-topic') ->> 'is_active', 'false', 'undoing a brand-new topic retires it');
select is((select (f ->> 'can_restore') || '|' || (f ->> 'is_active') from jsonb_array_elements(pg_temp.list() -> 'facts') f where f ->> 'topic' = 'zz-demo-topic'), 'false|false', 'nothing left to restore');

select is(pg_temp.decide(pg_temp.l(3), 'teach', 'aircon', null, 'Demo aircon wording.') ->> 'ok', 'true', 'teach over a seeded topic');
select is((select prev - 'updated_at' - 'updated_by' from public.cassy_lessons where id = pg_temp.l(3)), (select f from c_aircon), 'prev is the whole old row');
select is(pg_temp.fact('aircon') - 'body', (select f - 'body' from c_aircon), 'title, tier and keywords are kept when not sent');
select is(pg_temp.decide(pg_temp.l(3), 'retire') ->> 'ok', 'true', 'retire');
select is(pg_temp.fact('aircon') ->> 'is_active', 'false', 'retire turns the fact off');
select is(pg_temp.decide(pg_temp.l(3), 'restore') ->> 'ok', 'true', 'restore after retire');
select is(pg_temp.fact('aircon'), (select f from c_aircon), 'aircon is exactly as before the teach');
select is(pg_temp.decide(pg_temp.l(3), 'teach', 'aircon', null, 'Demo aircon wording two.') ->> 'ok', 'true', 'a restored lesson may be taught again');
select ok((select restored_at is null and status = 'taught' from public.cassy_lessons where id = pg_temp.l(3)), 'teaching again clears the restore mark');

select is(concat_ws(',', pg_temp.decide(pg_temp.l(4), 'retire') ->> 'reason', pg_temp.decide(pg_temp.l(4), 'restore') ->> 'reason',
             pg_temp.decide(pg_temp.l(4), 'delete') ->> 'reason', pg_temp.decide(gen_random_uuid(), 'bug') ->> 'reason'),
  'not_taught,not_taught,bad_decision,not_found', 'retire, restore, unknown decision and unknown lesson are refused');
select is(concat_ws(',', pg_temp.decide(pg_temp.l(4), 'not_a_lesson') ->> 'status', pg_temp.decide(pg_temp.l(5), 'bug') ->> 'status'), 'not_a_lesson,bug', 'not_a_lesson and bug are accepted');
select ok((select count(*) = 2 from public.cassy_lessons where id in (pg_temp.l(4), pg_temp.l(5)) and status in ('not_a_lesson', 'bug') and decided_by = 'Demo Owner' and topic is null),
  'they are recorded with the actor and teach nothing');
select is(concat_ws(',',
    pg_temp.decide(pg_temp.l(6), 'teach', 'Bad Topic', 'T', 'B') ->> 'reason',
    pg_temp.decide(pg_temp.l(6), 'teach', 'zz-new', null, 'B') ->> 'reason',
    pg_temp.decide(pg_temp.l(6), 'teach', 'zz-new', 'T', '  ') ->> 'reason',
    pg_temp.decide(pg_temp.l(6), 'teach', 'zz-new', 'T', repeat('a', 1201)) ->> 'reason',
    pg_temp.decide(pg_temp.l(6), 'teach', 'zz-new', 'T', 'B', 'secret') ->> 'reason'),
  'bad_topic,bad_title,bad_body,body_too_long,bad_tier', 'bad input is refused with its reason');
select is(concat_ws(',',
    pg_temp.decide(pg_temp.l(6), 'teach', 'zz-new', 'T', 'The door is 0000.') ->> 'reason',
    pg_temp.decide(pg_temp.l(6), 'teach', 'zz-new', 'Gate 1111', 'B') ->> 'reason',
    pg_temp.decide(pg_temp.l(6), 'teach', 'zz-new', 'T', 'Your PIN comes later.') ->> 'reason',
    pg_temp.decide(pg_temp.l(6), 'teach', 'zz-new', 'T', 'B', 'public', array['0000']) ->> 'reason',
    pg_temp.decide(pg_temp.l(6), 'teach', 'zz-new', 'T', 'It is {{WIFI_PASSWORD}}.', 'public') ->> 'reason'),
  'secret_in_text,secret_in_text,secret_in_text,secret_in_text,secret_in_text', 'a code in body, title or keywords, the word PIN, and a public Wi-Fi placeholder are refused');
select ok(not exists (select 1 from public.house_facts where topic = 'zz-new') and (select status = 'new' from public.cassy_lessons where id = pg_temp.l(6)), 'a refusal writes nothing');
select is(pg_temp.decide(pg_temp.l(6), 'teach', 'zz-new', 'Demo fee', rpad('The fee is PHP 1,000. ', 1200, 'a'), 'guest') ->> 'ok', 'true', 'a peso amount and a 1,200-character body are accepted');

-- 4b. an edit made elsewhere is never lost (the Telegram teach writes house_facts directly) ----------------------------------------------------------
select pg_temp.lesson(i) from generate_series(61, 64) i;
select is(pg_temp.decide(pg_temp.l(61), 'teach', 'zz-edit', 'Demo edit', 'First wording.') ->> 'ok', 'true', 'teach, before an outside edit');
select is((select taught from public.cassy_lessons where id = pg_temp.l(61)),
  '{"title": "Demo edit", "body": "First wording.", "keywords": ["demo", "edit"], "tier": "staff", "is_active": true}'::jsonb, 'taught holds what was written');
update public.house_facts set body = 'Edited elsewhere.', updated_by = 'telegram' where topic = 'zz-edit';
select is(pg_temp.decide(pg_temp.l(61), 'restore') ->> 'reason', 'changed_since', 'restore is refused after an outside edit');
select is(pg_temp.decide(pg_temp.l(61), 'retire') ->> 'reason', 'changed_since', 'retire is refused after an outside edit');
select is(pg_temp.fact('zz-edit') ->> 'body' || '|' || (pg_temp.fact('zz-edit') ->> 'is_active'), 'Edited elsewhere.|true', 'the newer edit is untouched');
select ok((select restored_at is null from public.cassy_lessons where id = pg_temp.l(61)), 'and the lesson is not marked restored');
update public.house_facts set body = 'First wording.', updated_by = 'telegram' where topic = 'zz-edit';
update public.house_facts set keywords = array['other'] where topic = 'zz-edit';
select is(pg_temp.decide(pg_temp.l(61), 'restore') ->> 'reason', 'changed_since', 'a keyword edit counts');
update public.house_facts set keywords = array['demo', 'edit'], tier = 'guest' where topic = 'zz-edit';
select is(pg_temp.decide(pg_temp.l(61), 'restore') ->> 'reason', 'changed_since', 'a tier edit counts');
update public.house_facts set tier = 'staff', title = 'Renamed' where topic = 'zz-edit';
select is(pg_temp.decide(pg_temp.l(61), 'retire') ->> 'reason', 'changed_since', 'a title edit counts');
update public.house_facts set title = 'Demo edit', is_active = false where topic = 'zz-edit';
select is(pg_temp.decide(pg_temp.l(61), 'restore') ->> 'reason', 'changed_since', 'switching the fact off elsewhere counts');
update public.house_facts set is_active = true where topic = 'zz-edit';
-- an edit between two teaches: the second can be undone back to the edit, the first then cannot undo over it
update public.house_facts set body = 'Edited between.' where topic = 'zz-edit';
select is(pg_temp.decide(pg_temp.l(62), 'teach', 'zz-edit', null, 'Second wording.') ->> 'ok', 'true', 'a second teach after the edit');
select is(pg_temp.decide(pg_temp.l(62), 'restore') ->> 'ok', 'true', 'it restores');
select is(pg_temp.decide(pg_temp.l(61), 'restore') ->> 'reason', 'changed_since', 'the first teach may not remove the edit');
select is(pg_temp.fact('zz-edit') ->> 'body', 'Edited between.', 'the edit is what is left');
-- retire, teach over the retired fact, then undo both steps
select is(pg_temp.decide(pg_temp.l(63), 'teach', 'zz-chain', 'Demo chain', 'One.') ->> 'ok', 'true', 'chain: first teach');
select is(concat_ws(',', pg_temp.decide(pg_temp.l(63), 'retire') ->> 'ok', pg_temp.decide(pg_temp.l(63), 'retire') ->> 'ok'), 'true,true', 'retiring twice is harmless');
select is(pg_temp.decide(pg_temp.l(64), 'teach', 'zz-chain', null, 'Two.') ->> 'ok', 'true', 'chain: teach over the retired fact');
select is(pg_temp.decide(pg_temp.l(64), 'restore') ->> 'ok', 'true', 'chain: undo the second');
select is(pg_temp.decide(pg_temp.l(63), 'restore') ->> 'ok', 'true', 'chain: undo the first');

-- 5. the 60-fact cap -----------------------------------------------------------------------------------------------------------------------------
insert into public.house_facts(topic, title, body, tier)
select 'zz-fill-' || i, 'Demo fill', 'Demo fill.', 'public'
  from generate_series(1, 60 - (select count(*)::int from public.house_facts where is_active and tier in ('public', 'guest'))) i;
select is((select count(*)::int from public.house_facts where is_active and tier in ('public', 'guest')), 60, 'fixture: exactly 60 active public or guest facts');
select is(concat_ws(',', pg_temp.decide(pg_temp.l(7), 'teach', 'zz-over', 'T', 'B', 'public') ->> 'reason', pg_temp.decide(pg_temp.l(7), 'teach', 'zz-demo-topic', null, 'B', 'guest') ->> 'reason'),
  'facts_full,facts_full', 'the 61st is refused: a new topic, and a retired one coming back');
select is(pg_temp.decide(pg_temp.l(7), 'teach', 'aircon', null, 'Edited at the cap.') ->> 'ok', 'true', 'editing one of the 60 is allowed');
select is(pg_temp.decide(pg_temp.l(8), 'teach', 'zz-staff-only', 'T', 'B', 'staff') ->> 'ok', 'true', 'a staff fact does not count');
select ok(pg_temp.decide(pg_temp.l(7), 'retire') ->> 'ok' = 'true' and pg_temp.decide(pg_temp.l(9), 'teach', 'zz-over', 'T', 'B', 'public') ->> 'ok' = 'true', 'after a retire there is room');
select is(pg_temp.decide(pg_temp.l(7), 'restore') ->> 'reason', 'facts_full', 'a restore cannot bring back a 61st either');

-- 6. the list ------------------------------------------------------------------------------------------------------------------------------------
select pg_temp.lesson(20, 'new', now() - interval '3 days');
select ok((select (select string_agg(k, ',' order by k collate "C") from jsonb_object_keys(r) k) = 'capture,facts,lessons'
             and (select string_agg(k, ',' order by k collate "C") from jsonb_object_keys(r -> 'lessons' -> 0) k) = 'bot_text,created_at,decided_at,decided_by,flags,guest_text,host_text,id,source,status,topic'
             and (select string_agg(k, ',' order by k collate "C") from jsonb_object_keys(r -> 'facts' -> 0) k) = 'body,can_restore,is_active,keywords,restore_id,tier,title,topic'
             and r -> 'capture' = 'true'::jsonb from (select pg_temp.list() r) x), 'the list has the contract keys');
select ok(position('demo-thread-' in pg_temp.list()::text) = 0 and pg_temp.list() -> 'lessons' -> 0 ->> 'id' = pg_temp.l(20)::text, 'no thread id leaves the database; new lessons come first');
select is((select string_agg(f ->> 'topic', ',' order by f ->> 'topic' collate "C") from jsonb_array_elements(pg_temp.list() -> 'facts') f),
  'aircon,zz-chain,zz-demo-topic,zz-edit,zz-new,zz-over,zz-staff-only', 'facts lists only topics a lesson taught');

-- 7. the week ------------------------------------------------------------------------------------------------------------------------------------
insert into public.concierge_turn_stats (at, probe, lint, flags) values
  ('2031-01-10', false, '{}',         '{reask,retry}'),
  ('2031-01-10', false, '{too_long}', '{reask}'),
  ('2031-01-10', false, '{exclaim}',  '{}'),
  ('2031-01-10', false, '{}',         '{lang_flip,repeat}'),
  ('2031-01-10', false, '{}',         '{}'),
  ('2031-01-10', true,  '{exclaim}',  '{dates_unread}'),
  ('2030-12-01', false, '{}',         '{dates_unread}');
select pg_temp.lesson(30, 'bug', '2031-01-10'), pg_temp.lesson(31, 'new', '2031-01-10');
insert into public.cassy_lessons(created_at, psid, source) values ('2031-01-10', 'demo-flag', 'flag');
select is((public.cassy_week_v1('2031-01-01') - 'flagged' - 'flag_counts' - 'takeovers' - 'lessons_new'),
  '{"turns": 5, "linted": 2, "rules": [{"rule": "exclaim", "n": 1}, {"rule": "too_long", "n": 1}], "misses": 0, "teach": []}'::jsonb, 'the old keys are unchanged');
select is(public.cassy_week_v1('2031-01-01') -> 'flagged', '4'::jsonb, 'flagged counts a turn once for flags or lint, never a probe');
select is(public.cassy_week_v1('2031-01-01') -> 'flag_counts', '[{"flag": "reask", "n": 2}, {"flag": "lang_flip", "n": 1}, {"flag": "repeat", "n": 1}]'::jsonb, 'top three flags, from flags only');
select is(public.cassy_week_v1('2031-01-01') -> 'takeovers', '2'::jsonb, 'takeovers since p_since, whatever their status');
select is(public.cassy_week_v1('2031-01-01') -> 'lessons_new', to_jsonb((select count(*)::int from public.cassy_lessons where status = 'new')), 'lessons_new counts every new row, of any age');

-- 8. retention -----------------------------------------------------------------------------------------------------------------------------------
delete from public.cassy_lessons;
delete from public.guest_topics;
select pg_temp.lesson(41, 'new', now() - interval '181 days'), pg_temp.lesson(42, 'not_a_lesson', now() - interval '181 days'), pg_temp.lesson(43, 'bug', now() - interval '181 days'),
       pg_temp.lesson(44, 'taught', now() - interval '400 days'), pg_temp.lesson(45, 'new', now() - interval '179 days'), pg_temp.lesson(46, 'bug', now() - interval '179 days'),
       pg_temp.lesson(48, 'taught', now() - interval '181 days'), pg_temp.lesson(49, 'taught', now() - interval '179 days');
update public.cassy_lessons set restored_at = now() where id in (pg_temp.l(48), pg_temp.l(49));
select is(public.guest_retention_nightly_v1(), 4, 'the nightly job reports the rows it deleted');
select is((select string_agg(psid, ',' order by psid) from public.cassy_lessons), 'demo-thread-44,demo-thread-45,demo-thread-46,demo-thread-49',
  'older than 180 days, only a live teach stays: a taught-then-restored row goes too');
select ok((select last_error_code is null and consecutive_failures = 0 from public.job_heartbeats where job_name = 'guest-retention-nightly'), 'heartbeat: succeeded');
create function pg_temp.boom() returns trigger language plpgsql as $f$ begin raise exception 'synthetic purge failure'; end $f$;
create trigger zz_cassy_boom before delete on public.cassy_lessons for each row execute function pg_temp.boom();
select pg_temp.lesson(47, 'new', now() - interval '200 days');
select is(public.guest_retention_nightly_v1(), -1, 'a failed lesson purge is not reported as success');
select ok((select last_error_code = 'LESSON_PURGE_FAILED' and consecutive_failures = 1 from public.job_heartbeats where job_name = 'guest-retention-nightly'), 'heartbeat: failed, with its code');

select * from finish();
rollback;
