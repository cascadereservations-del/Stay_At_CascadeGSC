begin;
select plan(88);

-- Quirks release (D-463): the "No reply needed" rule (s_cf_waiting_v1, concierge_no_reply_v1), the open verifier findings list and the booking site funnel.
-- Synthetic fixtures only (psids zzqk-*, uuids e4630000-..., names "Zz"); every expectation is worked by hand from the fixture; times are relative to now(), which is fixed inside the transaction.
-- Run: scripts/recovery/p6/migration-rehearsal-on-host.sh <backup-set> supabase/releases/quirks_20261230.release.json supabase/tests/database/quirks.sql

-- baseline grants for a --no-acl rehearsal restore (idempotent, rolled back with the suite)
grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt(), auth.role() to anon, authenticated, service_role;
grant execute on function public.current_staff_authorized(text, uuid) to authenticated, service_role;
grant execute on function public.current_staff_active(text[]) to authenticated, service_role;
grant execute on function public.concierge_conversations_v1(integer), public.notices_v1(uuid) to authenticated;

create temp table _t(k text primary key, v jsonb);
grant all on _t to public;
create function pg_temp.as_user(p_uid uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated', 'aal', 'aal1', 'iat', 1790000000)::text, true),
         set_config('role', 'authenticated', true);
$$;
grant execute on function pg_temp.as_user(uuid) to public;
create function pg_temp.as_anon() returns void language sql as $$ select set_config('role', 'anon', true) $$;
grant execute on function pg_temp.as_anon() to public;
create function pg_temp.try(p text) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  execute p into r;
  return coalesce(r, 'null'::jsonb);
exception when others then
  return jsonb_build_object('err', sqlstate, 'msg', sqlerrm);
end $f$;
grant execute on function pg_temp.try(text) to public;
create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('e4630000-0000-4000-8000-0000000000' || p)::uuid $$;
grant execute on function pg_temp.id(text) to public;
create function pg_temp.iso(p timestamptz) returns text language sql immutable as $$ select to_char(p at time zone 'utc', 'YYYY-MM-DD"T"HH24:MI:SS"Z"') $$;
grant execute on function pg_temp.iso(timestamptz) to public;
-- a chat history: one turn (guest or bot) with its time text
create function pg_temp.hist(p_role text, p_at text) returns jsonb language sql immutable as $$
  select jsonb_build_array(jsonb_build_object('role', p_role, 'text', 'Zz hello', 'at', p_at))
$$;
grant execute on function pg_temp.hist(text, text) to public;
create function pg_temp.thread(p_psid text, p_hist jsonb, p_human timestamptz, p_no_reply timestamptz default null) returns void language sql as $$
  insert into public.concierge_threads(psid, guest_name, human_until, bot_turns, history, updated_at, no_reply_at)
  values (p_psid, 'Zz Guest', p_human, 0, p_hist, now(), p_no_reply)
$$;
create function pg_temp.needs(p_psid text) returns boolean language sql stable as $$ select needs_reply from public.s_cf_waiting_v1() where psid = p_psid $$;

insert into public.properties(id, name, is_active) values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Cascade Hideaway', true) on conflict (id) do nothing;
insert into auth.users(id, email) values (pg_temp.id('01'), 'zzqk-owner@example.com'), (pg_temp.id('03'), 'zzqk-cleaner@example.com');
insert into public.staff_access_profiles(user_id, role) values (pg_temp.id('01'), 'owner'), (pg_temp.id('03'), 'cleaner');

-- Shape ---------------------------------------------------------------------------------------------------------------------------------------------
select has_column('public', 'concierge_threads', 'no_reply_at', 'no_reply_at exists');
select has_function('public', 'concierge_no_reply_v1', array['text', 'timestamp with time zone'], 'concierge_no_reply_v1(text, timestamptz) exists');
select is((select count(*) from pg_proc where proname = 'concierge_no_reply_v1' and pronamespace = 'public'::regnamespace), 1::bigint, 'one concierge_no_reply_v1, no overload');
select has_function('public', 'staff_app_facts_v1', array[]::text[], 'staff_app_facts_v1 exists');
select has_function('public', 'staff_verifier_findings_v1', array[]::text[], 'staff_verifier_findings_v1 exists');
select has_function('public', 'staff_site_funnel_v1', array['integer'], 'staff_site_funnel_v1 exists');
select ok(not exists (select 1 from pg_trigger where tgrelid in ('public.concierge_handoffs'::regclass, 'public.concierge_threads'::regclass) and not tgisinternal),
  'no trigger on concierge_handoffs or concierge_threads: closing a hand-off cannot message a guest or Telegram');

-- 1. The waiting rule (s_cf_waiting_v1) ------------------------------------------------------------------------------------------------------------
select pg_temp.thread('zzqk-a', pg_temp.hist('guest', pg_temp.iso(now() - interval '1 day')), now() + interval '1 day');                                  -- guest 1 day ago, host holds the chat
select pg_temp.thread('zzqk-b', pg_temp.hist('guest', pg_temp.iso(now() - interval '8 days')), now() + interval '1 day');                                 -- guest turn older than 7 days
select pg_temp.thread('zzqk-c', pg_temp.hist('guest', pg_temp.iso(now() - interval '1 day')), now() + interval '1 day', now() - interval '1 hour');       -- staff said no reply needed after that turn
select pg_temp.thread('zzqk-d', pg_temp.hist('guest', pg_temp.iso(now() - interval '1 hour')), now() + interval '1 day', now() - interval '1 day');       -- guest wrote after the no-reply
select pg_temp.thread('zzqk-e', pg_temp.hist('bot', pg_temp.iso(now() - interval '1 hour')), now() + interval '1 day');                                    -- last turn is not the guest's
select pg_temp.thread('zzqk-f', pg_temp.hist('guest', 'not a time'), now() + interval '1 day');                                                            -- unreadable time
select pg_temp.thread('zzqk-g', pg_temp.hist('guest', pg_temp.iso(now() - interval '1 day')), now() - interval '1 hour');                                   -- host hold has ended
select pg_temp.thread('zzqk-h', pg_temp.hist('guest', pg_temp.iso(now() - interval '10 days')), null);                                                     -- old turn, no hold, but an open hand-off
insert into public.concierge_handoffs(psid, guest_name, guest_text, risk, status) values ('zzqk-h', 'Zz Guest', 'Zz needs a person', 'access', 'open');
select pg_temp.thread('zzqk-i', pg_temp.hist('guest', 'not a time'), now() + interval '1 day', now() - interval '1 hour');                                  -- unreadable time and a no-reply: counts as newer
select pg_temp.thread('zzqk-j', '[]'::jsonb, null);                                                                                                         -- empty chat, no hold, one open hand-off
insert into public.concierge_handoffs(psid, guest_name, guest_text, risk, status, created_at) values ('zzqk-j', 'Zz Guest', 'Zz hand-off', 'access', 'open', now() - interval '2 hours');
select pg_temp.thread('zzqk-k', pg_temp.hist('guest', pg_temp.iso(now() - interval '1 day')), now() + interval '1 day', now() - interval '2 days');       -- no-reply older than the guest turn: guest counts

select is(pg_temp.needs('zzqk-a'), true, 'a guest turn one day old under a host hold needs a reply');
select is(pg_temp.needs('zzqk-b'), false, 'a guest turn older than 7 days does not');
select is(pg_temp.needs('zzqk-c'), false, 'a guest turn older than no_reply_at does not');
select is(pg_temp.needs('zzqk-d'), true, 'a guest turn newer than no_reply_at needs a reply again');
select is(pg_temp.needs('zzqk-e'), false, 'a last turn that is not the guest''s does not');
select is(pg_temp.needs('zzqk-f'), true, 'an unreadable time counts as newer (fails towards showing)');
select is(pg_temp.needs('zzqk-g'), false, 'without a host hold the guest turn alone does not');
select is(pg_temp.needs('zzqk-h'), true, 'an open hand-off needs a reply by itself, whatever the age of the turn');
select is(pg_temp.needs('zzqk-i'), true, 'an unreadable time stays newer than a no-reply (contract)');
select is(pg_temp.needs('zzqk-k'), true, 'a no-reply older than the guest turn does not hide it');
select is((select waiting_since from public.s_cf_waiting_v1() where psid = 'zzqk-j'), now() - interval '2 hours', 'waiting_since is the oldest open hand-off');
select is((select waiting_since from public.s_cf_waiting_v1() where psid = 'zzqk-c'), null::timestamptz, 'waiting_since is null when no reply is needed');

-- 2. concierge_no_reply_v1 ---------------------------------------------------------------------------------------------------------------------------
select pg_temp.thread('zzqk-n1', pg_temp.hist('guest', pg_temp.iso(now() - interval '1 hour')), now() + interval '2 days');
insert into public.concierge_handoffs(psid, guest_name, guest_text, risk, status, created_at) values
  ('zzqk-n1', 'Zz Guest', 'Zz one', 'access', 'open', now() - interval '3 hours'), ('zzqk-n1', 'Zz Guest', 'Zz two', 'payment', 'open', now() - interval '2 hours'),
  ('zzqk-n1', 'Zz Guest', 'Zz old', 'access', 'sent', now() - interval '5 days');
select pg_temp.as_user(pg_temp.id('03'));
insert into _t values ('nr_cleaner', pg_temp.try($q$select public.concierge_no_reply_v1('zzqk-n1')$q$));
reset role;
select pg_temp.as_anon();
insert into _t values ('nr_anon', pg_temp.try($q$select public.concierge_no_reply_v1('zzqk-n1')$q$));
reset role;
select ok((select v ->> 'err' = '42501' and v ->> 'msg' = 'staff access denied' from _t where k = 'nr_cleaner') and (select v ->> 'err' = '42501' from _t where k = 'nr_anon'),
  'a cleaner is refused with 42501 staff access denied and anon cannot call it');
select ok((select count(*) = 3 from public.concierge_handoffs where psid = 'zzqk-n1' and status in ('open', 'sent')) and (select no_reply_at is null from public.concierge_threads where psid = 'zzqk-n1'),
  'the refused calls changed nothing');
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('nr_one', pg_temp.try($q$select public.concierge_no_reply_v1('zzqk-n1')$q$));
insert into _t values ('nr_two', pg_temp.try($q$select public.concierge_no_reply_v1('zzqk-n1')$q$));
insert into _t values ('nr_none', pg_temp.try($q$select public.concierge_no_reply_v1('zzqk-nope')$q$));
reset role;
select is((select v - 'no_reply_at' from _t where k = 'nr_one'), '{"ok": true, "psid": "zzqk-n1", "handoffs_closed": 2}'::jsonb, 'the owner closes the two open hand-offs and the answer names them');
select is((select (v ->> 'no_reply_at')::timestamptz from _t where k = 'nr_one'), now(), 'no_reply_at in the answer is now()');
select is((select no_reply_at from public.concierge_threads where psid = 'zzqk-n1'), now(), 'the thread carries no_reply_at');
select is((select string_agg(status || ':' || n, ',' order by status) from (select status, count(*) n from public.concierge_handoffs where psid = 'zzqk-n1' group by status) s), 'dismissed:2,sent:1',
  'the two open rows are dismissed (allowed by the CHECK) and the sent row is untouched');
select is((select count(*) from public.concierge_handoffs where psid = 'zzqk-n1' and status = 'dismissed' and resolved_by = 'staff app (no reply needed)' and resolved_at = now() and sent_text is null), 2::bigint,
  'dismissed rows carry resolved_by, resolved_at and no sent text');
select is((select human_until from public.concierge_threads where psid = 'zzqk-n1'), now() + interval '2 days', 'human_until is not touched');
select is(pg_temp.needs('zzqk-n1'), false, 'the thread no longer needs a reply');
select is((select v - 'no_reply_at' from _t where k = 'nr_two'), '{"ok": true, "psid": "zzqk-n1", "handoffs_closed": 0}'::jsonb, 'a repeat call is safe and closes nothing more');
select is((select v from _t where k = 'nr_none'), '{"ok": false, "outcome": "not_found"}'::jsonb, 'an unknown psid answers not_found');
select is((select count(*) from public.admin_audit_log where entity_table = 'concierge_threads' and entity_id = md5('zzqk-n1')::uuid and reason = 'No reply needed' and actor_user_id = pg_temp.id('01')), 2::bigint,
  'one audit row per successful call, with the staff user');
select ok(not exists (select 1 from public.admin_audit_log where entity_id = md5('zzqk-n1')::uuid and (after_state::text ilike '%zz%' or before_state::text ilike '%zz%')),
  'the audit states carry psid_short and counts only, never the psid or guest text');
-- a new guest turn after the no-reply, and a new hand-off, both need a reply again
update public.concierge_threads set history = history || jsonb_build_array(jsonb_build_object('role', 'guest', 'text', 'Zz again', 'at', pg_temp.iso(now() + interval '1 minute'))) where psid = 'zzqk-n1';
select is(pg_temp.needs('zzqk-n1'), true, 'a guest turn after the no-reply needs a reply again');
update public.concierge_threads set history = history || jsonb_build_array(jsonb_build_object('role', 'bot', 'text', 'Zz ok', 'at', pg_temp.iso(now() + interval '2 minutes'))) where psid = 'zzqk-n1';
select is(pg_temp.needs('zzqk-n1'), false, 'a bot turn after that clears it (the last turn is not the guest''s)');
insert into public.concierge_handoffs(psid, guest_name, guest_text, risk, status) values ('zzqk-n1', 'Zz Guest', 'Zz new', 'access', 'open');
select is(pg_temp.needs('zzqk-n1'), true, 'a hand-off opened after the no-reply counts by itself');

-- 2b. A1.1: p_seen_at guard (a message that arrived after the screen was loaded is never dismissed unseen)
create function pg_temp.msg(p_role text, p_at text) returns jsonb language sql immutable as $$ select jsonb_build_object('role', p_role, 'text', 'Zz hello', 'at', p_at) $$;
grant execute on function pg_temp.msg(text, text) to public;
create function pg_temp.ms(p timestamptz) returns text language sql immutable as $$ select to_char(p at time zone 'utc', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"') $$;
grant execute on function pg_temp.ms(timestamptz) to public;
create function pg_temp.seen(p_psid text, p_seen timestamptz) returns jsonb language plpgsql as $f$
begin
  perform pg_temp.as_user(pg_temp.id('01'));
  return pg_temp.try(format('select public.concierge_no_reply_v1(%L, %L::timestamptz)', p_psid, p_seen));
end $f$;
grant execute on function pg_temp.seen(text, timestamptz) to public;
select pg_temp.thread('zzqk-s1', jsonb_build_array(pg_temp.msg('guest', pg_temp.ms(now() - interval '1 hour'))), now() + interval '1 day');
select pg_temp.thread('zzqk-s2', jsonb_build_array(pg_temp.msg('guest', pg_temp.ms(now() - interval '1 hour'))), now() + interval '1 day');
select pg_temp.thread('zzqk-s3', jsonb_build_array(pg_temp.msg('guest', pg_temp.ms(now() - interval '1 hour'))), now() + interval '1 day');
select pg_temp.thread('zzqk-s4', jsonb_build_array(pg_temp.msg('guest', 'not a time')), now() + interval '1 day');
select pg_temp.thread('zzqk-s5', jsonb_build_array(pg_temp.msg('guest', pg_temp.ms(now() - interval '1 hour')), pg_temp.msg('bot', pg_temp.ms(now() - interval '30 minutes'))), now() + interval '1 day');
select pg_temp.thread('zzqk-s6', jsonb_build_array(pg_temp.msg('guest', pg_temp.ms(now() - interval '2 hours')), pg_temp.msg('guest', 'not a time')), now() + interval '1 day');
select pg_temp.thread('zzqk-s7', jsonb_build_array(pg_temp.msg('guest', to_char(date_trunc('milliseconds', now() - interval '1 hour') at time zone 'utc', 'YYYY-MM-DD"T"HH24:MI:SS.MS') || '456Z')), now() + interval '1 day');
select pg_temp.thread('zzqk-s8', jsonb_build_array(pg_temp.msg('guest', pg_temp.ms(now() - interval '1 hour'))), now() + interval '1 day');
select pg_temp.thread('zzqk-s9', jsonb_build_array(pg_temp.msg('guest', pg_temp.ms(now() - interval '1 hour'))), now() + interval '1 day');
insert into public.concierge_handoffs(psid, guest_name, guest_text, risk, status) select p, 'Zz Guest', 'Zz open', 'access', 'open' from unnest(array['zzqk-s1', 'zzqk-s2', 'zzqk-s3', 'zzqk-s5', 'zzqk-s9']) p;
insert into _t values ('s1', pg_temp.seen('zzqk-s1', now() - interval '2 hours'));          -- a guest turn newer than what staff saw
insert into _t values ('s2', pg_temp.seen('zzqk-s2', date_trunc('milliseconds', now() - interval '1 hour')));   -- exactly the turn staff saw
insert into _t values ('s3', pg_temp.seen('zzqk-s3', now()));                                 -- staff saw everything and more
insert into _t values ('s4', pg_temp.seen('zzqk-s4', now() - interval '5 years'));            -- unreadable turn time: no check
insert into _t values ('s5', pg_temp.seen('zzqk-s5', now() - interval '2 hours'));            -- the last turn is the bot's but the last GUEST turn is newer
insert into _t values ('s6', pg_temp.seen('zzqk-s6', now() - interval '3 hours'));            -- last guest turn unreadable (an earlier one is readable and newer): no check
insert into _t values ('s7', pg_temp.seen('zzqk-s7', date_trunc('milliseconds', now() - interval '1 hour')));   -- microseconds in the turn, milliseconds in seen: equal
reset role;
select is((select v from _t where k = 's1'), '{"ok": false, "outcome": "newer_message"}'::jsonb, 'a guest turn newer than p_seen_at answers newer_message');
select ok((select no_reply_at is null from public.concierge_threads where psid = 'zzqk-s1') and (select count(*) = 1 from public.concierge_handoffs where psid = 'zzqk-s1' and status = 'open')
          and not exists (select 1 from public.admin_audit_log where entity_id = md5('zzqk-s1')::uuid), 'newer_message changes nothing: no no_reply_at, the hand-off stays open, no audit row');
select is((select v ->> 'ok' from _t where k = 's2'), 'true', 'seen at exactly the last guest turn goes through');
select is((select v ->> 'handoffs_closed' from _t where k = 's2'), '1', 'and closes the open hand-off');
select is((select v ->> 'ok' from _t where k = 's3'), 'true', 'seen later than the last guest turn goes through');
select is((select v ->> 'ok' from _t where k = 's4'), 'true', 'an unreadable last guest turn time skips the check');
select is((select v ->> 'outcome' from _t where k = 's5'), 'newer_message', 'the last GUEST turn counts, not the last turn (a bot reply after it does not hide it)');
select ok((select no_reply_at is null from public.concierge_threads where psid = 'zzqk-s5') and (select count(*) = 1 from public.concierge_handoffs where psid = 'zzqk-s5' and status = 'open'), 'that refusal changed nothing either');
select is((select v ->> 'ok' from _t where k = 's6'), 'true', 'the last guest turn by position decides: unreadable there means no check');
select is((select v ->> 'ok' from _t where k = 's7'), 'true', 'a turn time with microseconds is compared to the millisecond');
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('s9a', pg_temp.try($q$select public.concierge_no_reply_v1('zzqk-s9', null)$q$));
insert into _t values ('s9b', pg_temp.try($q$select public.concierge_no_reply_v1('zzqk-s9')$q$));
reset role;
select is((select v ->> 'ok' from _t where k = 's9a'), 'true', 'a null p_seen_at skips the check (the default, as before)');
select is((select v ->> 'handoffs_closed' from _t where k = 's9b'), '0', 'the one-argument call still works and a repeat is safe');
select pg_temp.as_user(pg_temp.id('03'));
insert into _t values ('s_cleaner', pg_temp.try($q$select public.concierge_no_reply_v1('zzqk-s8', now() - interval '1 year')$q$));
reset role;
select is((select v ->> 'err' from _t where k = 's_cleaner'), '42501', 'p_seen_at does not bypass the gate: a cleaner is refused before anything is read');

-- K1-5: seen mode closes only hand-offs raised no later than what is saved, and stores the last guest turn time (not now()) as no_reply_at
select pg_temp.thread('zzqk-t1', jsonb_build_array(pg_temp.msg('guest', pg_temp.ms(now() - interval '1 hour'))), now() + interval '1 day');
select pg_temp.thread('zzqk-t2', jsonb_build_array(pg_temp.msg('guest', pg_temp.ms(now() - interval '1 hour'))), now() + interval '1 day');
select pg_temp.thread('zzqk-t4', jsonb_build_array(pg_temp.msg('guest', pg_temp.ms(now() - interval '1 hour'))), now() + interval '1 day');
update public.concierge_threads set updated_at = now() - interval '1 hour' where psid in ('zzqk-t1', 'zzqk-t2', 'zzqk-t4');
insert into public.concierge_handoffs(psid, guest_name, guest_text, risk, status, created_at) values
  ('zzqk-t1', 'Zz Guest', 'Zz same turn', 'access', 'open', now() - interval '1 hour' + interval '5 seconds'),   -- raised while the saved turn was processed: counts as saved
  ('zzqk-t1', 'Zz Guest', 'Zz not saved yet', 'access', 'open', now()),                                         -- raised for a message that is not on the thread yet
  ('zzqk-t4', 'Zz Guest', 'Zz newer', 'access', 'open', now());
insert into _t values ('t1', pg_temp.seen('zzqk-t1', date_trunc('milliseconds', now() - interval '1 hour')));
insert into _t values ('t2', pg_temp.seen('zzqk-t2', date_trunc('milliseconds', now() - interval '1 hour')));
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('t4', pg_temp.try($q$select public.concierge_no_reply_v1('zzqk-t4')$q$));
reset role;
select is((select v ->> 'handoffs_closed' from _t where k = 't1'), '1', 'K1-5: the hand-off raised with the saved turn is closed, the one for an unsaved message is not');
select is((select string_agg(guest_text || ':' || status, ',' order by guest_text) from public.concierge_handoffs where psid = 'zzqk-t1'), 'Zz not saved yet:open,Zz same turn:dismissed', 'K1-5: a hand-off newer than the saved thread stays open');
select is(date_trunc('milliseconds', (select no_reply_at from public.concierge_threads where psid = 'zzqk-t1')), date_trunc('milliseconds', now() - interval '1 hour'), 'K1-5: no_reply_at is the last guest turn time, not now()');
select is(pg_temp.needs('zzqk-t1'), true, 'K1-5: the thread still needs a reply (the open hand-off)');
select is(pg_temp.needs('zzqk-t2'), false, 'K1-5: with no hand-off the thread is cleared after the click');
update public.concierge_threads set history = history || jsonb_build_array(pg_temp.msg('guest', pg_temp.ms(now() - interval '30 minutes'))), updated_at = now() where psid = 'zzqk-t2';
select is(pg_temp.needs('zzqk-t2'), true, 'K1-5: a message saved after the click (its time is the webhook start, before the click) shows again');
select is((select v ->> 'handoffs_closed' from _t where k = 't4'), '1', 'K1-5: without p_seen_at every open hand-off is closed, as before');
select is((select no_reply_at from public.concierge_threads where psid = 'zzqk-s4'), now(), 'K1-5: an unreadable last guest turn time stores now()');

-- 3. the readers that follow the rule -------------------------------------------------------------------------------------------------------------------
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('conv', pg_temp.try($q$select jsonb_object_agg(psid, needs_reply) from public.concierge_conversations_v1(100) where psid in ('zzqk-a', 'zzqk-c', 'zzqk-f')$q$));
insert into _t values ('notices', pg_temp.try(format('select public.notices_v1(%L::uuid)', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd')));
reset role;
select is((select v from _t where k = 'conv'), '{"zzqk-a": true, "zzqk-c": false, "zzqk-f": true}'::jsonb, 'concierge_conversations_v1 (not replaced) carries needs_reply from the new rule');
select is((select (v ->> 'inbox_open')::int from _t where k = 'notices'), (select count(*)::int from public.s_cf_waiting_v1() where needs_reply), 'notices_v1 inbox_open (Home) equals the threads that need a reply');

-- 4. staff_verifier_findings_v1 --------------------------------------------------------------------------------------------------------------------------
insert into public.verifier_findings(key, check_id, severity, title, detail, status, first_seen, last_seen) values
  ('zzqk:k1', 'V24', 'yellow', 'Zz meter late', jsonb_build_object('kind', 'meter_late_entry', 'days', 5, 'checkout', '2026-11-20', 'session_id', pg_temp.id('aa'),
     'guest', 'Zz Guest Name', 'note', 'Zz secret note', 'email', 'zz@example.com', 'psid', 'zzqk-a', 'asked', 'Zz message text'), 'open', now() - interval '3 days', now() + interval '1 day'),
  ('zzqk:k2', 'V1', 'red', 'Zz overlap', jsonb_build_object('guest', 'Zz Guest', 'from', '2026-12-05', 'to', '2026-12-07', 'uid', 'zz-uid', 'n', 2, 'title', 'Zz x',
     'reading', jsonb_build_object('nested', 1), 'kind', repeat('z', 41), 'accepted', true), 'open', now() - interval '1 day', now() + interval '2 days'),
  ('zzqk:k3', 'V2', 'red', 'Zz resolved', '{"from": "2026-12-01"}', 'resolved', now() - interval '5 days', now() + interval '3 days'),
  ('zzqk:k4', 'V3', 'yellow', 'Zz acknowledged', '{"from": "2026-12-01"}', 'acknowledged', now() - interval '5 days', now() + interval '3 days'),
  ('zzqk:k5', 'V5', 'yellow', 'Zz array detail', '[1, 2]', 'open', now() - interval '1 day', now() + interval '1 day' - interval '1 minute'),
  ('zzqk:k6', 'V5', 'yellow', 'Zz scalar detail', '"abc"', 'open', now() - interval '1 day', now() + interval '1 day' - interval '2 minutes');
insert into public.verifier_findings(key, check_id, severity, title, detail, status, first_seen, last_seen)
  select 'zzqk:bulk' || g, 'V5', 'yellow', 'Zz bulk ' || g, '{}', 'open', now() - interval '2 days', now() - (g || ' minutes')::interval from generate_series(1, 205) g;
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('vf', pg_temp.try('select public.staff_verifier_findings_v1()'));
reset role;
select pg_temp.as_user(pg_temp.id('03'));
insert into _t values ('vf_cleaner', pg_temp.try('select public.staff_verifier_findings_v1()'));
reset role;
select pg_temp.as_anon();
insert into _t values ('vf_anon', pg_temp.try('select public.staff_verifier_findings_v1()'));
reset role;
select ok((select v ->> 'ok' = 'true' and jsonb_array_length(v -> 'findings') = 200 from _t where k = 'vf'), 'the list answers ok and is cut at 200');
select is((select array[v #>> '{findings,0,key}', v #>> '{findings,1,key}'] from _t where k = 'vf'), array['zzqk:k2', 'zzqk:k1'], 'newest last_seen first');
select ok((select not exists (select 1 from jsonb_array_elements(v -> 'findings') e where e ->> 'key' in ('zzqk:k3', 'zzqk:k4')) from _t where k = 'vf'), 'a resolved or acknowledged finding is not listed (open only)');
select is((select array(select jsonb_object_keys(e -> 'detail') order by 1) from _t, jsonb_array_elements(v -> 'findings') e where k = 'vf' and e ->> 'key' = 'zzqk:k1'),
  array['checkout', 'days', 'kind', 'session_id'], 'a meter finding keeps its allow-listed keys and loses guest, note, email, psid and asked');
select is((select array(select jsonb_object_keys(e -> 'detail') order by 1) from _t, jsonb_array_elements(v -> 'findings') e where k = 'vf' and e ->> 'key' = 'zzqk:k2'),
  array['from', 'n', 'to'], 'guest, uid, title, accepted, a nested object and a string over 40 characters are all cut');
select is((select e -> 'detail' from _t, jsonb_array_elements(v -> 'findings') e where k = 'vf' and e ->> 'key' = 'zzqk:k5'), '{}'::jsonb, 'a malformed array detail answers {} and does not raise');
select is((select e -> 'detail' from _t, jsonb_array_elements(v -> 'findings') e where k = 'vf' and e ->> 'key' = 'zzqk:k6'), '{}'::jsonb, 'a malformed scalar detail answers {} and does not raise');
select is((select array(select jsonb_object_keys(e) order by 1) from _t, jsonb_array_elements(v -> 'findings') e where k = 'vf' and e ->> 'key' = 'zzqk:k1'),
  array['check_id', 'detail', 'first_seen', 'key', 'last_seen', 'reopen_cause', 'severity', 'title'], 'each finding has exactly the contract keys (R1 added reopen_cause)');
select ok((select v ->> 'err' = '42501' and v ->> 'msg' = 'staff access denied' from _t where k = 'vf_cleaner') and (select v ->> 'err' = '42501' from _t where k = 'vf_anon'), 'a cleaner and anon are refused (42501)');

-- 5. staff_site_funnel_v1 ----------------------------------------------------------------------------------------------------------------------------
delete from public.site_funnel_events;   -- rolled back with the suite: the copy's real events would blur the counts
create function pg_temp.ev(p_session uuid, p_name text, p_at timestamptz, p_vp text default 'mobile', p_err text default null) returns void language sql as $$
  insert into public.site_funnel_events(session_id, event_name, occurred_at, viewport_group, error_code, page_version) values (p_session, p_name, p_at, p_vp, p_err, 'zz')
$$;
-- s1: a full visit; two date selections, one Airbnb tap, one contact tap
select pg_temp.ev(pg_temp.id('b1'), n, now() - interval '3 hours' + (i || ' seconds')::interval)
  from unnest(array['page_view', 'hero_check_dates', 'date_range_selected', 'date_range_selected', 'guest_details_started', 'guest_details_valid',
                    'payment_method_viewed', 'receipt_selected', 'reservation_submit', 'reservation_success', 'airbnb_outbound', 'contact_outbound']) with ordinality u(n, i);
-- s2: submits and fails: two errors of one code, one of another; one Airbnb tap
select pg_temp.ev(pg_temp.id('b2'), n, now() - interval '4 hours' + (i || ' seconds')::interval, 'desktop', e)
  from unnest(array['page_view', 'date_range_selected', 'reservation_submit', 'reservation_error', 'reservation_error', 'reservation_error', 'airbnb_outbound'],
              array[null, null, null, 'zz_err_a', 'zz_err_a', 'zz_err_b', null]) with ordinality u(n, e, i);
-- s3: one page view; s4: two page views ten minutes apart (both real)
select pg_temp.ev(pg_temp.id('b3'), 'page_view', now() - interval '5 hours');
select pg_temp.ev(pg_temp.id('b4'), 'page_view', now() - interval '6 hours');
select pg_temp.ev(pg_temp.id('b4'), 'page_view', now() - interval '6 hours' + interval '10 minutes');
-- s5: two page views one second apart (automatic); s6: 31 page views (automatic); s7: no viewport (automatic)
select pg_temp.ev(pg_temp.id('b5'), 'page_view', now() - interval '8 hours');
select pg_temp.ev(pg_temp.id('b5'), 'page_view', now() - interval '8 hours' + interval '1 second');
select pg_temp.ev(pg_temp.id('b6'), 'page_view', now() - interval '10 hours' + (g * 20 || ' seconds')::interval) from generate_series(1, 31) g;
select pg_temp.ev(pg_temp.id('b7'), 'page_view', now() - interval '11 hours', null);
-- ten page-view-only sessions that start in one minute (automatic wave) and one session with a step in that minute (kept)
select pg_temp.ev(('e4630000-0000-4000-8000-0000000001' || lpad(g::text, 2, '0'))::uuid, 'page_view', date_trunc('minute', now() - interval '12 hours') + (g || ' seconds')::interval) from generate_series(1, 10) g;
select pg_temp.ev(pg_temp.id('b8'), 'page_view', date_trunc('minute', now() - interval '12 hours') + interval '30 seconds');
select pg_temp.ev(pg_temp.id('b8'), 'hero_check_dates', date_trunc('minute', now() - interval '12 hours') + interval '40 seconds');
-- nine sessions in another minute: below the wave size, all real
select pg_temp.ev(('e4630000-0000-4000-8000-0000000002' || lpad(g::text, 2, '0'))::uuid, 'page_view', date_trunc('minute', now() - interval '14 hours') + (g || ' seconds')::interval) from generate_series(1, 9) g;
-- an old session 40 days back (outside 30 days, inside 90)
select pg_temp.ev(pg_temp.id('b9'), 'page_view', now() - interval '40 days');

select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('fn30', pg_temp.try('select public.staff_site_funnel_v1()'));
insert into _t values ('fn90', pg_temp.try('select public.staff_site_funnel_v1(90)'));
insert into _t values ('fn0', pg_temp.try('select public.staff_site_funnel_v1(0)'));
insert into _t values ('fn500', pg_temp.try('select public.staff_site_funnel_v1(500)'));
insert into _t values ('fnnull', pg_temp.try('select public.staff_site_funnel_v1(null)'));
reset role;
select pg_temp.as_user(pg_temp.id('03'));
insert into _t values ('fn_cleaner', pg_temp.try('select public.staff_site_funnel_v1(30)'));
reset role;
select pg_temp.as_anon();
insert into _t values ('fn_anon', pg_temp.try('select public.staff_site_funnel_v1(30)'));
reset role;
select is((select v - 'steps' - 'first_event_at' - 'since' from _t where k = 'fn30'),
  '{"ok": true, "days": 30, "sessions": 14, "page_views": 15, "likely_automatic": 13, "errors": [{"code": "zz_err_a", "n": 2}, {"code": "zz_err_b", "n": 1}], "contact": {"airbnb_outbound": 2, "contact_outbound": 1}}'::jsonb,
  '30 days: 13 automatic (2 views in 1 s, 31 views, no viewport, the 10 wave sessions), 14 real sessions with 15 page views, errors by count, contact taps');
select is((select jsonb_agg(jsonb_build_array(e ->> 'event', e -> 'sessions', e -> 'events')) from _t, jsonb_array_elements(v -> 'steps') e where k = 'fn30'),
  '[["page_view", 14, 15], ["hero_check_dates", 2, 2], ["date_range_selected", 2, 3], ["guest_details_started", 1, 1], ["guest_details_valid", 1, 1], ["payment_method_viewed", 1, 1], ["receipt_selected", 1, 1], ["reservation_submit", 2, 2], ["reservation_success", 1, 1]]'::jsonb,
  'the nine steps in the contract order, distinct sessions and events (sessions 2, events 3 for the repeated date selection)');
select is((select (v ->> 'sessions')::int from _t where k = 'fn90'), 15, '90 days also counts the 40 day old session');
select is((select (v ->> 'first_event_at')::timestamptz from _t where k = 'fn30'), now() - interval '40 days', 'first_event_at is the earliest event in the table, even outside the window');
select is((select (v ->> 'since')::date from _t where k = 'fn30'), (now() at time zone 'Asia/Manila')::date - 29, 'since is the first Manila date of the 30 day window');
select is((select array[v ->> 'days', (select v ->> 'days' from _t where k = 'fn500'), (select v ->> 'days' from _t where k = 'fnnull'), (select v ->> 'days' from _t where k = 'fn90')] from _t where k = 'fn0'), array['1', '90', '30', '90'], 'p_days is clamped to 1..90 and null reads 30');
select ok((select position(pg_temp.id('b1')::text in v::text) = 0 and position(pg_temp.id('b2')::text in v::text) = 0 from _t where k = 'fn30'), 'the answer carries no session id');
select ok((select v ->> 'err' = '42501' and v ->> 'msg' = 'staff access denied' from _t where k = 'fn_cleaner') and (select v ->> 'err' = '42501' from _t where k = 'fn_anon'), 'a cleaner and anon are refused (42501)');

-- 6. staff_app_facts_v1 (A1.2) -------------------------------------------------------------------------------------------------------------------------
delete from public.calendar_sync_log;       -- rolled back with the suite: the copy's real log would hide the fixture
delete from public.guide_sessions;
delete from public.guide_events;
insert into public.calendar_sync_log(property_id, source, synced_at, status) values
  ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'airbnb', now() - interval '3 hours', 'ok'), ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'airbnb', now() - interval '2 hours', 'ok'),
  ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'airbnb', now() - interval '1 hour', 'error');
create function pg_temp.mday(p int) returns date language sql stable as $$ select (now() at time zone 'Asia/Manila')::date + p $$;
grant execute on function pg_temp.mday(int) to public;
-- real stays on a rehearsal copy would overlap the fixtures (direct stays cannot overlap) and change the counts: cancel them for this suite (triggers off, rolled back)
alter table public.calendar_events disable trigger user;
update public.calendar_events set status = 'cancelled' where status <> 'cancelled';
insert into public.calendar_events(id, property_id, uid, source, checkin_date, checkout_date, status, created_at) values
  (pg_temp.id('c1'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zzqk-d1', 'direct', pg_temp.mday(5), pg_temp.mday(7), 'confirmed', now() - interval '5 hours'),     -- listed
  (pg_temp.id('c2'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zzqk-d2', 'direct', pg_temp.mday(-4), pg_temp.mday(-2), 'confirmed', now() - interval '9 days'),    -- ended two days ago
  (pg_temp.id('c3'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zzqk-d3', 'direct', pg_temp.mday(5), pg_temp.mday(7), 'cancelled', now() - interval '5 hours'),     -- cancelled
  (pg_temp.id('c4'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zzqk-d4', 'airbnb', pg_temp.mday(5), pg_temp.mday(7), 'confirmed', now() - interval '5 hours'),     -- not direct
  (pg_temp.id('c5'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zzqk-d5', 'direct', pg_temp.mday(61), pg_temp.mday(63), 'confirmed', now() - interval '5 hours'),   -- check-in beyond 60 days
  (pg_temp.id('c6'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zzqk-d6', 'direct', pg_temp.mday(60), pg_temp.mday(61), 'confirmed', now() - interval '5 hours'),   -- check-in on day 60: listed
  (pg_temp.id('c7'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zzqk-d7', 'direct', pg_temp.mday(-2), pg_temp.mday(0), 'confirmed', now() - interval '3 days'),     -- in progress, checks out today: listed
  (pg_temp.id('c8'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zzqk-g1', 'airbnb', pg_temp.mday(2), pg_temp.mday(4), 'confirmed', now() - interval '1 day'),
  (pg_temp.id('c9'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zzqk-g2', 'airbnb', pg_temp.mday(-10), pg_temp.mday(-5), 'confirmed', now() - interval '12 days');
insert into public.guide_threads(id, property_id, calendar_event_id, checkin_date, checkout_date, guest_label) values
  (pg_temp.id('d1'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', pg_temp.id('c8'), pg_temp.mday(2), pg_temp.mday(4), 'Zz'),
  (pg_temp.id('d2'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', pg_temp.id('c9'), pg_temp.mday(-10), pg_temp.mday(-5), 'Zz'),
  (pg_temp.id('d3'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', pg_temp.id('f9'), pg_temp.mday(0), pg_temp.mday(3), 'Zz');     -- its calendar event does not exist
insert into public.guide_sessions(token_hash, thread_id, expires_at, created_at) values
  (md5('zzqk-1') || md5('zzqk-1'), pg_temp.id('d1'), now() + interval '9 days', now()),                                  -- today: inside (check-in minus 3 days is yesterday)
  (md5('zzqk-2') || md5('zzqk-2'), pg_temp.id('d1'), now() + interval '9 days', now() - interval '1 day'),               -- on check-in minus 3 days: inside
  (md5('zzqk-3') || md5('zzqk-3'), pg_temp.id('d1'), now() + interval '9 days', now() - interval '2 days'),              -- the day before that: outside
  (md5('zzqk-4') || md5('zzqk-4'), pg_temp.id('d2'), now() + interval '9 days', now()),                                  -- after that stay's check-out: outside
  (md5('zzqk-5') || md5('zzqk-5'), pg_temp.id('d3'), now() + interval '9 days', now()),                                  -- no calendar event: outside
  (md5('zzqk-6') || md5('zzqk-6'), pg_temp.id('d1'), now() + interval '9 days', now() - interval '31 days');             -- older than 30 days: not counted
insert into public.guide_events(device, name, received_at, at) values ('zzqkdevice01', 'zz_event', now() - interval '12 days', now() - interval '12 days'), ('zzqkdevice01', 'zz_event', now() - interval '1 day', now() - interval '1 day');
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('facts', pg_temp.try('select public.staff_app_facts_v1()'));
reset role;
select pg_temp.as_user(pg_temp.id('03'));
insert into _t values ('facts_cleaner', pg_temp.try('select public.staff_app_facts_v1()'));
reset role;
select pg_temp.as_anon();
insert into _t values ('facts_anon', pg_temp.try('select public.staff_app_facts_v1()'));
reset role;
select is((select array(select jsonb_object_keys(v) order by 1) from _t where k = 'facts'), array['airbnb_synced_at', 'booking_created', 'guide', 'ok'], 'the facts have exactly the contract keys');
select is((select (v ->> 'airbnb_synced_at')::timestamptz from _t where k = 'facts'), now() - interval '2 hours', 'airbnb_synced_at is the newest ok Airbnb sync (an error row is ignored)');
select is((select array(select e.key from _t, jsonb_each(v -> 'booking_created') e where k = 'facts' and e.key like 'zzqk-%' order by 1)), array['zzqk-d1', 'zzqk-d6', 'zzqk-d7'],
  'booking_created lists direct, confirmed stays that end today or later and start within 60 days (not ended, cancelled, Airbnb or beyond 60 days)');
select is((select v -> 'booking_created' ->> 'zzqk-d1' from _t where k = 'facts'), pg_temp.ms(now() - interval '5 hours'), 'a booking is stamped with its created_at as UTC ISO text');
select ok((select not exists (select 1 from jsonb_each(v -> 'booking_created') e where not exists (select 1 from public.calendar_events c where c.uid = e.key and c.source = 'direct' and c.status = 'confirmed' and c.checkout_date >= pg_temp.mday(0) and c.checkin_date <= pg_temp.mday(60))) from _t where k = 'facts'),
  'every listed uid, real or fixture, is a direct confirmed stay inside the window');
select is((select v #>> '{guide,sign_ins_30d}' from _t where k = 'facts'), '5', 'sign_ins_30d counts the sessions of the last 30 days only');
select is((select v #>> '{guide,sign_ins_outside_stay_30d}' from _t where k = 'facts'), '3', 'outside stay: before check-in minus 3 days, after check-out, or no stay found');
select is((select (v #>> '{guide,first_event_at}')::timestamptz from _t where k = 'facts'), now() - interval '12 days', 'first_event_at is the earliest guide event');
select ok((select position('zzqk' in (v -> 'guide')::text) = 0 and position(md5('zzqk-1') in v::text) = 0 from _t where k = 'facts'), 'the guide block carries counts only: no token, thread or name');
select ok((select v ->> 'err' = '42501' and v ->> 'msg' = 'staff access denied' from _t where k = 'facts_cleaner') and (select v ->> 'err' = '42501' from _t where k = 'facts_anon'), 'a cleaner and anon are refused (42501)');

-- Grants ---------------------------------------------------------------------------------------------------------------------------------------------
select ok(not exists (select 1 from unnest(array['public.concierge_no_reply_v1(text, timestamptz)', 'public.staff_verifier_findings_v1()', 'public.staff_site_funnel_v1(integer)', 'public.staff_app_facts_v1()']) f
                       where has_function_privilege('anon', f, 'execute') or not has_function_privilege('authenticated', f, 'execute') or not has_function_privilege('service_role', f, 'execute')),
  'the four new functions: no anon, authenticated and service_role granted');
select ok(not has_function_privilege('anon', 'public.s_cf_waiting_v1()', 'execute') and not has_function_privilege('authenticated', 'public.s_cf_waiting_v1()', 'execute')
          and not has_function_privilege('service_role', 'public.s_cf_waiting_v1()', 'execute'), 's_cf_waiting_v1 stays internal (no client role)');
select ok(not has_any_column_privilege('anon', 'public.concierge_threads', 'select') and not has_any_column_privilege('authenticated', 'public.concierge_threads', 'select')
          and not has_any_column_privilege('authenticated', 'public.concierge_threads', 'update'), 'concierge_threads is still not readable or writable by a client role');

select * from finish();
rollback;
