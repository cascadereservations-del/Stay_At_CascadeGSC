-- Release cassy_inbox_20261220: Honey's limited guest inbox, the Cassy draft log and the reply templates (database side).
-- Synthetic, invented data only (public repo). Rows and the writes run as the owner role; only the RPC and table-privilege checks run as anon / authenticated / service_role.
-- Everything rolls back. The CI database is row-less: nothing here depends on existing rows (the seed is counted by its own airbnb_key).
--   staff  o1 owner  a1 admin (p1)  c1 cleaner (p1)  c2 cleaner (no property)  f1 finance (p1)  i1 inspector (p1)  l1 laundry (p1)  m1 maintenance (p1)  d1 disabled cleaner (p1)  x1 signed in, no profile
--   properties  p1 main fixture, p2 range edges, p3 guide-only stay, p4 a direct booking with its DIRECT: mirror row in airbnb_reservations
begin;
select plan(102);

grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;
grant execute on function public.current_staff_authorized(text, uuid) to authenticated, service_role;

create temp table _t(k text primary key, v jsonb);
grant all on _t to public;

create function pg_temp.as_user(p_uid uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated', 'aal', 'aal1', 'iat', extract(epoch from now())::bigint + 60)::text, true),
         set_config('role', 'authenticated', true);
$$;
grant execute on function pg_temp.as_user(uuid) to public;
create function pg_temp.as_anon() returns void language sql as $$ select set_config('role', 'anon', true) $$;
grant execute on function pg_temp.as_anon() to public;
create function pg_temp.as_service() returns void language sql as $$ select set_config('role', 'service_role', true) $$;
grant execute on function pg_temp.as_service() to public;
create function pg_temp.try(p text) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  execute p into r;
  return coalesce(r, 'null'::jsonb);
exception when others then
  return jsonb_build_object('err', sqlstate, 'msg', sqlerrm);
end $f$;
grant execute on function pg_temp.try(text) to public;
create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('e2201200-0000-4000-8000-0000000000' || p)::uuid $$;
-- The reply template seed names the production property; recovery CI (no property row) omits it, so seed checks hold on production data only.
create function pg_temp.no_prod() returns boolean language sql stable as $$ select not exists (select 1 from public.properties where id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd') $$;
grant execute on function pg_temp.id(text) to public;
create function pg_temp.today() returns date language sql stable as $$ select (now() at time zone 'Asia/Manila')::date $$;
grant execute on function pg_temp.today() to public;

-- =============================================================================================================================================
-- Fixtures
-- =============================================================================================================================================
insert into auth.users(id) values (pg_temp.id('01')), (pg_temp.id('02')), (pg_temp.id('03')), (pg_temp.id('04')), (pg_temp.id('05')), (pg_temp.id('06')), (pg_temp.id('07')), (pg_temp.id('08')), (pg_temp.id('09')), (pg_temp.id('0a'));
insert into public.properties(id, name, is_active) values (pg_temp.id('f1'), 'Zz Inbox One', true), (pg_temp.id('f2'), 'Zz Inbox Two', true), (pg_temp.id('f3'), 'Zz Inbox Three', true), (pg_temp.id('f4'), 'Zz Inbox Four', true);
insert into public.staff_access_profiles(user_id, role, disabled_at) values
  (pg_temp.id('01'), 'owner', null), (pg_temp.id('02'), 'admin', null), (pg_temp.id('03'), 'cleaner', null), (pg_temp.id('04'), 'cleaner', null), (pg_temp.id('05'), 'finance', null),
  (pg_temp.id('06'), 'inspector', null), (pg_temp.id('07'), 'laundry', null), (pg_temp.id('08'), 'maintenance', null), (pg_temp.id('09'), 'cleaner', now());
insert into public.staff_property_access(user_id, property_id)
select pg_temp.id(u), pg_temp.id('f1') from unnest(array['02', '03', '05', '06', '07', '08', '09']) u;

-- p1 stays: A1 Airbnb in-house, D1 direct T+2, D2 direct T+6, A2 Airbnb T+10, D3 direct T+13, D4 direct left 4 days ago (the 6th: cut), A3 Airbnb cancelled, D5 direct pending
insert into public.airbnb_reservations(id, property_id, confirmation_code, status, guest_name, checkin_date, checkout_date) values
  (pg_temp.id('a1'), pg_temp.id('f1'), 'ZZINBOX01', 'confirmed', 'Zz Anna Cruz', pg_temp.today() - 1, pg_temp.today() + 1),
  (pg_temp.id('a2'), pg_temp.id('f1'), 'ZZINBOX02', 'confirmed', 'Zz Beth', pg_temp.today() + 10, pg_temp.today() + 12),
  (pg_temp.id('a3'), pg_temp.id('f1'), 'ZZINBOX03', 'cancelled', 'Zz Cancelled', pg_temp.today() + 3, pg_temp.today() + 4),
  (pg_temp.id('a4'), pg_temp.id('f1'), 'ZZINBOX04', 'confirmed', 'Zz Store', pg_temp.today() + 40, pg_temp.today() + 42);
insert into public.booking_inquiries(id, property_id, guest_name, checkin_date, checkout_date, status, source) values
  (pg_temp.id('b1'), pg_temp.id('f1'), 'Zz Dana Lee', pg_temp.today() + 2, pg_temp.today() + 4, 'confirmed', 'direct'),
  (pg_temp.id('b2'), pg_temp.id('f1'), 'Zz Eli', pg_temp.today() + 6, pg_temp.today() + 8, 'confirmed', 'direct'),
  (pg_temp.id('b3'), pg_temp.id('f1'), 'Zz Fay', pg_temp.today() + 13, pg_temp.today() + 15, 'confirmed', 'direct'),
  (pg_temp.id('b4'), pg_temp.id('f1'), 'Zz Gus', pg_temp.today() - 6, pg_temp.today() - 4, 'completed', 'direct'),
  (pg_temp.id('b5'), pg_temp.id('f1'), 'Zz Pending', pg_temp.today() + 20, pg_temp.today() + 22, 'pending', 'direct');
-- Messenger threads: D1 has 10 turns (guest, bot, host mixed) and last_host_at; an unbound thread carries D1's guest name; a thread with a garbage booking_flow
insert into public.concierge_threads(psid, guest_name, booking_flow, history, last_host_at)
select 'zz-p-d1', 'Zz Dana Lee', jsonb_build_object('step', 'confirmed', 'booking_id', pg_temp.id('b1')),
       (select jsonb_agg(jsonb_build_object('role', case when i % 2 = 1 then 'guest' when i % 4 = 0 then 'host' else 'bot' end, 'text', 'm' || i,
                                            'at', to_char(now() - interval '1 day' + i * interval '1 minute', 'YYYY-MM-DD"T"HH24:MI:SS"Z"')) order by i) from generate_series(1, 10) i),
       '2026-11-20T01:00:00Z'::timestamptz;
insert into public.concierge_threads(psid, guest_name, booking_flow, history) values
  ('zz-p-d2', 'Zz Eli', jsonb_build_object('booking_id', pg_temp.id('b2')), '[{"role":"guest","text":"d2 hello","at":"2026-11-29T01:00:00Z"}]'),
  ('zz-p-d3', 'Zz Fay', jsonb_build_object('booking_id', pg_temp.id('b3')), '[{"role":"guest","text":"d3 hello","at":"2026-11-29T01:00:00Z"}]'),
  ('zz-p-d4', 'Zz Gus', jsonb_build_object('booking_id', pg_temp.id('b4')), '[{"role":"guest","text":"d4 hello","at":"2026-11-29T01:00:00Z"}]'),
  ('zz-p-d5', 'Zz Pending', jsonb_build_object('booking_id', pg_temp.id('b5')), '[{"role":"guest","text":"d5 hello","at":"2026-11-29T01:00:00Z"}]'),
  ('zz-unbound', 'Zz Dana Lee', null, '[{"role":"guest","text":"unbound name match","at":"2026-11-29T01:00:00Z"}]'),
  ('zz-garbage', 'Zz Eli', '{"booking_id":"not-a-uuid"}', '[{"role":"guest","text":"garbage flow","at":"2026-11-29T01:00:00Z"}]');
insert into public.concierge_handoffs(psid, guest_text, risk, status) values ('zz-p-d1', 'zz handoff open', 'low', 'open'), ('zz-p-d1', 'zz handoff done', 'low', 'sent');
-- Airbnb messages: A1 has 10, A2 one, the cancelled A3 one
insert into public.airbnb_guest_messages(property_id, reservation_id, gmail_message_id, sent_at, body_masked)
select pg_temp.id('f1'), pg_temp.id('a1'), 'zz-gm-a1-' || i, now() - interval '2 hours' + i * interval '1 minute', 'a' || i from generate_series(1, 10) i;
insert into public.airbnb_guest_messages(property_id, reservation_id, gmail_message_id, sent_at, body_masked) values
  (pg_temp.id('f1'), pg_temp.id('a2'), 'zz-gm-a2-1', now() - interval '1 hour', 'beth hello'),
  (pg_temp.id('f1'), pg_temp.id('a3'), 'zz-gm-a3-1', now() - interval '1 hour', 'cancelled hello');
-- guide: one thread bound to D1 through its calendar row, one thread whose calendar row does not exist
insert into public.calendar_events(id, property_id, uid, source, checkin_date, checkout_date, guest_name, status)
values (pg_temp.id('c1'), pg_temp.id('f1'), 'cascade-direct-' || pg_temp.id('b1'), 'direct', pg_temp.today() + 2, pg_temp.today() + 4, 'Zz Dana Lee', 'confirmed');
insert into public.guide_threads(id, property_id, calendar_event_id, checkin_date, checkout_date, guest_label, last_guest_at, last_staff_at) values
  (pg_temp.id('d1'), pg_temp.id('f1'), pg_temp.id('c1'), pg_temp.today() + 2, pg_temp.today() + 4, 'Zz Dana', now() - interval '2 hours', now() - interval '1 hour'),
  (pg_temp.id('d2'), pg_temp.id('f1'), pg_temp.id('ff'), pg_temp.today() + 2, pg_temp.today() + 4, 'Zz Lost', now(), null);
alter table public.guide_messages disable trigger guide_messages_push;
insert into public.guide_messages(thread_id, sender, body, client_msg_id, created_at) values
  (pg_temp.id('d1'), 'guest', 'g-hello', 'zz-inbox-msg-01', now() - interval '2 hours'),
  (pg_temp.id('d1'), 'staff', 'g-reply', 'zz-inbox-msg-02', now() - interval '1 hour'),
  (pg_temp.id('d2'), 'guest', 'lost thread', 'zz-inbox-msg-03', now());
-- p2: range edges, each stay has one Airbnb message. In-house, arrives T+14 (kept), arrives T+15 (out), left T-7 (kept), left T-8 (out)
insert into public.airbnb_reservations(id, property_id, confirmation_code, status, guest_name, checkin_date, checkout_date) values
  (pg_temp.id('e1'), pg_temp.id('f2'), 'ZZINBOX11', 'confirmed', 'Zz In', pg_temp.today() - 1, pg_temp.today() + 1),
  (pg_temp.id('e2'), pg_temp.id('f2'), 'ZZINBOX12', 'confirmed', 'Zz Arr14', pg_temp.today() + 14, pg_temp.today() + 16),
  (pg_temp.id('e3'), pg_temp.id('f2'), 'ZZINBOX13', 'confirmed', 'Zz Arr15', pg_temp.today() + 15, pg_temp.today() + 17),
  (pg_temp.id('e4'), pg_temp.id('f2'), 'ZZINBOX14', 'completed', 'Zz Left7', pg_temp.today() - 9, pg_temp.today() - 7),
  (pg_temp.id('e5'), pg_temp.id('f2'), 'ZZINBOX15', 'completed', 'Zz Left8', pg_temp.today() - 10, pg_temp.today() - 8);
insert into public.airbnb_guest_messages(property_id, reservation_id, gmail_message_id, sent_at, body_masked)
select pg_temp.id('f2'), pg_temp.id('e' || i), 'zz-gm-e' || i, now() - interval '1 hour', 'edge ' || i from generate_series(1, 5) i;
-- p3: a guide-only stay (no booking behind it)
insert into public.calendar_events(id, property_id, uid, source, checkin_date, checkout_date, guest_name, status)
values (pg_temp.id('c3'), pg_temp.id('f3'), 'zz-guide-only', 'airbnb', pg_temp.today(), pg_temp.today() + 2, 'Zz Gwen Solo', 'confirmed');
insert into public.guide_threads(id, property_id, calendar_event_id, checkin_date, checkout_date, guest_label, last_guest_at)
values (pg_temp.id('d3'), pg_temp.id('f3'), pg_temp.id('c3'), pg_temp.today(), pg_temp.today() + 2, 'Zz Gwen', now());
insert into public.guide_messages(thread_id, sender, body, client_msg_id) values (pg_temp.id('d3'), 'guest', 'solo hello', 'zz-inbox-msg-04');
-- p4: a confirmed direct booking and the mirror row apply_direct_booking_transition writes into airbnb_reservations (source 'direct', code DIRECT:<id>), with its calendar row linked to the mirror
insert into public.booking_inquiries(id, property_id, guest_name, checkin_date, checkout_date, status, source)
values (pg_temp.id('b6'), pg_temp.id('f4'), 'Zz Hana Mirror', pg_temp.today() + 1, pg_temp.today() + 3, 'confirmed', 'direct');
insert into public.airbnb_reservations(id, property_id, confirmation_code, source, status, guest_name, checkin_date, checkout_date)
values (pg_temp.id('a5'), pg_temp.id('f4'), 'DIRECT:' || pg_temp.id('b6'), 'direct', 'confirmed', 'Zz Hana Mirror', pg_temp.today() + 1, pg_temp.today() + 3);
insert into public.calendar_events(id, property_id, uid, source, checkin_date, checkout_date, guest_name, status, linked_reservation_id)
values (pg_temp.id('c4'), pg_temp.id('f4'), 'cascade-direct-' || pg_temp.id('b6'), 'direct', pg_temp.today() + 1, pg_temp.today() + 3, 'Zz Hana Mirror', 'confirmed', pg_temp.id('a5'));
insert into public.guide_threads(id, property_id, calendar_event_id, checkin_date, checkout_date, guest_label, last_guest_at)
values (pg_temp.id('d4'), pg_temp.id('f4'), pg_temp.id('c4'), pg_temp.today() + 1, pg_temp.today() + 3, 'Zz Hana', now());
insert into public.guide_messages(thread_id, sender, body, client_msg_id) values (pg_temp.id('d4'), 'guest', 'mirror guide hello', 'zz-inbox-msg-05');
insert into public.concierge_threads(psid, guest_name, booking_flow, history)
values ('zz-p-d6', 'Zz Hana Mirror', jsonb_build_object('booking_id', pg_temp.id('b6')), '[{"role":"guest","text":"mirror messenger hello","at":"2026-11-29T01:00:00Z"}]');

-- =============================================================================================================================================
-- 1. Shape and grants
-- =============================================================================================================================================
select ok((select count(*) = 3 and bool_and(c.relrowsecurity) from pg_class c join pg_namespace n on n.oid = c.relnamespace
            where n.nspname = 'public' and c.relname in ('airbnb_guest_messages', 'cassy_draft_log', 'reply_templates')), 'shape: the three new tables exist with row level security on');
select ok(not exists (select 1 from pg_policies where schemaname = 'public' and tablename in ('airbnb_guest_messages', 'cassy_draft_log', 'reply_templates')), 'shape: no policy is defined (only the definer functions and the service role touch them)');
select ok(not exists (select 1 from unnest(array['airbnb_guest_messages', 'cassy_draft_log', 'reply_templates']) t, unnest(array['select', 'insert', 'update', 'delete']) p
                       where has_table_privilege('anon', 'public.' || t, p) or has_table_privilege('authenticated', 'public.' || t, p)), 'grants: anon and authenticated hold no table privilege on any of the three');
select ok(not exists (select 1 from unnest(array['airbnb_guest_messages', 'cassy_draft_log', 'reply_templates']) t, unnest(array['select', 'insert', 'update']) p
                       where has_any_column_privilege('anon', 'public.' || t, p) or has_any_column_privilege('authenticated', 'public.' || t, p)), 'grants: and no column-level privilege either');
select pg_temp.as_anon();
insert into _t values ('anon_gm', pg_temp.try('select count(*) from public.airbnb_guest_messages'));
insert into _t values ('anon_log', pg_temp.try('select count(*) from public.cassy_draft_log'));
insert into _t values ('anon_rt', pg_temp.try('select count(*) from public.reply_templates'));
reset role;
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('auth_gm', pg_temp.try('select count(*) from public.airbnb_guest_messages'));
insert into _t values ('auth_log', pg_temp.try('select count(*) from public.cassy_draft_log'));
insert into _t values ('auth_rt', pg_temp.try('select count(*) from public.reply_templates'));
reset role;
select ok((select count(*) = 6 and bool_and(v ->> 'err' = '42501') from _t where k in ('anon_gm', 'anon_log', 'anon_rt', 'auth_gm', 'auth_log', 'auth_rt')),
          'grants: select from airbnb_guest_messages, cassy_draft_log and reply_templates is refused (42501) for anon and for a signed-in owner');
select ok(has_function_privilege('service_role', 'public.airbnb_guest_message_store_v1(uuid,uuid,text,timestamptz,text)', 'execute')
      and has_function_privilege('service_role', 'public.s_inbox_recent_raw_v1(uuid)', 'execute')
      and not has_function_privilege('anon', 'public.airbnb_guest_message_store_v1(uuid,uuid,text,timestamptz,text)', 'execute')
      and not has_function_privilege('authenticated', 'public.airbnb_guest_message_store_v1(uuid,uuid,text,timestamptz,text)', 'execute')
      and not has_function_privilege('anon', 'public.s_inbox_recent_raw_v1(uuid)', 'execute')
      and not has_function_privilege('authenticated', 'public.s_inbox_recent_raw_v1(uuid)', 'execute'), 'grants: the store and the five-recent read belong to service_role alone');
select ok(not exists (select 1 from pg_proc p, aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
                       where p.oid in ('public.airbnb_guest_message_store_v1(uuid,uuid,text,timestamptz,text)'::regprocedure, 'public.s_inbox_recent_raw_v1(uuid)'::regprocedure,
                                       'public.log_cassy_draft_v1(text,text,text,text,boolean,integer)'::regprocedure, 'public.list_reply_templates_v1(uuid,text)'::regprocedure,
                                       'public.save_reply_template_v1(uuid,uuid,text,text,text,text,text,integer,integer)'::regprocedure, 'public.archive_reply_template_v1(uuid,integer)'::regprocedure)
                         and a.grantee = 0), 'grants: no new function is executable by PUBLIC (ML-21)');
select ok(has_function_privilege('authenticated', 'public.log_cassy_draft_v1(text,text,text,text,boolean,integer)', 'execute')
      and has_function_privilege('authenticated', 'public.list_reply_templates_v1(uuid,text)', 'execute')
      and has_function_privilege('authenticated', 'public.save_reply_template_v1(uuid,uuid,text,text,text,text,text,integer,integer)', 'execute')
      and has_function_privilege('authenticated', 'public.archive_reply_template_v1(uuid,integer)', 'execute')
      and not has_function_privilege('anon', 'public.log_cassy_draft_v1(text,text,text,text,boolean,integer)', 'execute')
      and not has_function_privilege('anon', 'public.list_reply_templates_v1(uuid,text)', 'execute')
      and not has_function_privilege('anon', 'public.save_reply_template_v1(uuid,uuid,text,text,text,text,text,integer,integer)', 'execute')
      and not has_function_privilege('anon', 'public.archive_reply_template_v1(uuid,integer)', 'execute')
      and not has_function_privilege('service_role', 'public.save_reply_template_v1(uuid,uuid,text,text,text,text,text,integer,integer)', 'execute'), 'grants: signed-in staff run the log and the three template RPCs; anon cannot; service_role cannot save');
select ok(not has_function_privilege('authenticated', 'public.s_reply_template_secret_kind_v1(text)', 'execute') and not has_function_privilege('anon', 'public.s_reply_template_secret_kind_v1(text)', 'execute')
      and not has_function_privilege('authenticated', 'public.s_reply_template_unknown_placeholder_v1(text)', 'execute') and not has_function_privilege('anon', 'public.s_reply_template_unknown_placeholder_v1(text)', 'execute')
      and not has_function_privilege('authenticated', 'public.guest_retention_nightly_v1()', 'execute'), 'grants: the two template checks and the nightly job are closed to clients');
select ok((select bool_and(p.prosecdef and p.proconfig = array['search_path=public, pg_temp']) and count(*) = 7 from pg_proc p
            where p.oid in ('public.airbnb_guest_message_store_v1(uuid,uuid,text,timestamptz,text)'::regprocedure, 'public.s_inbox_recent_raw_v1(uuid)'::regprocedure,
                            'public.log_cassy_draft_v1(text,text,text,text,boolean,integer)'::regprocedure, 'public.list_reply_templates_v1(uuid,text)'::regprocedure,
                            'public.save_reply_template_v1(uuid,uuid,text,text,text,text,text,integer,integer)'::regprocedure, 'public.archive_reply_template_v1(uuid,integer)'::regprocedure, 'public.s_reply_template_secret_kind_v1(text)'::regprocedure)),
          'shape: the six RPCs and the secret-kind check are security definer with search_path = public, pg_temp');
select ok((select p.prosecdef and p.proconfig = array['search_path=""'] from pg_proc p where p.oid = 'public.guest_retention_nightly_v1()'::regprocedure), 'shape: the nightly job keeps its empty search_path');
select ok(exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'concierge_threads' and column_name = 'last_host_at' and data_type = 'timestamp with time zone' and is_nullable = 'YES' and column_default is null),
          'shape: concierge_threads.last_host_at is a nullable timestamptz with no default');
select ok((select count(*) = 4 from information_schema.columns where table_schema = 'public' and table_name = 'reply_templates' and column_name in ('airbnb_key', 'airbnb_schedule', 'airbnb_live_hash', 'airbnb_checked_on')), 'shape: reply_templates carries the four Airbnb tracking columns');

-- =============================================================================================================================================
-- 2. Role map
-- =============================================================================================================================================
select ok(public.staff_access_allowed('cleaner', 'read_guest_inbox_limited', null, null), 'roles: a cleaner may read the limited guest inbox');
select ok(public.staff_access_allowed('cleaner', 'read_operations', null, null) and public.staff_access_allowed('cleaner', 'submit_cleaning', null, null) and public.staff_access_allowed('cleaner', 'report_supply', null, null), 'roles: a cleaner keeps read_operations, submit_cleaning and report_supply');
select ok(not exists (select 1 from unnest(array['manage_guest_inbox', 'manage_operations', 'manage_booking', 'manage_staff', 'read_finance', 'approve_payment', 'approve_refund', 'manage_privacy', 'manage_inventory', 'manage_maintenance', 'inspect_cleaning', 'publish_rate_policy']) a
                       where public.staff_access_allowed('cleaner', a, null, null)), 'roles: a cleaner is still refused every manage, finance and privacy action');
select ok(not exists (select 1 from unnest(array['owner', 'admin', 'finance', 'inspector', 'laundry', 'maintenance', 'nobody']) r where public.staff_access_allowed(r, 'read_guest_inbox_limited', null, null)), 'roles: no other role gets read_guest_inbox_limited');
select ok(not public.staff_access_allowed('cleaner', 'read_guest_inbox_limited', now(), null), 'roles: a disabled profile is refused');
select ok((select bool_and(public.staff_access_allowed('owner', a, null, null) and public.staff_access_allowed('admin', a, null, null))
             from unnest(array['manage_staff', 'approve_payment', 'read_finance', 'read_operations', 'manage_operations', 'inspect_cleaning', 'submit_cleaning', 'manage_inventory', 'manage_maintenance', 'manage_privacy', 'manage_booking', 'approve_refund', 'publish_rate_policy', 'manage_guest_inbox', 'report_supply']) a),
          'roles: owner and admin keep all fifteen actions');
select ok(public.staff_access_allowed('finance', 'approve_payment', null, null) and public.staff_access_allowed('finance', 'read_finance', null, null) and public.staff_access_allowed('finance', 'read_operations', null, null) and public.staff_access_allowed('finance', 'approve_refund', null, null)
      and not public.staff_access_allowed('finance', 'report_supply', null, null) and not public.staff_access_allowed('finance', 'manage_operations', null, null), 'roles: finance is unchanged');
select ok(public.staff_access_allowed('inspector', 'inspect_cleaning', null, null) and public.staff_access_allowed('inspector', 'report_supply', null, null) and public.staff_access_allowed('inspector', 'submit_cleaning', null, null) and public.staff_access_allowed('inspector', 'read_operations', null, null)
      and not public.staff_access_allowed('inspector', 'manage_operations', null, null)
      and public.staff_access_allowed('laundry', 'report_supply', null, null) and public.staff_access_allowed('laundry', 'read_operations', null, null) and not public.staff_access_allowed('laundry', 'submit_cleaning', null, null)
      and public.staff_access_allowed('maintenance', 'manage_maintenance', null, null) and public.staff_access_allowed('maintenance', 'read_operations', null, null) and not public.staff_access_allowed('maintenance', 'report_supply', null, null), 'roles: inspector, laundry and maintenance are unchanged');
select pg_temp.as_user(pg_temp.id('03'));
insert into _t values ('c1_limited', to_jsonb(public.current_staff_authorized('read_guest_inbox_limited', pg_temp.id('f1'))));
insert into _t values ('c1_manage', to_jsonb(public.current_staff_authorized('manage_operations', pg_temp.id('f1'))));
insert into _t values ('c1_inbox', to_jsonb(public.current_staff_authorized('manage_guest_inbox', pg_temp.id('f1'))));
insert into _t values ('c1_other_house', to_jsonb(public.current_staff_authorized('read_guest_inbox_limited', pg_temp.id('f2'))));
reset role;
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('c2_limited', to_jsonb(public.current_staff_authorized('read_guest_inbox_limited', pg_temp.id('f1'))));
reset role;
select pg_temp.as_user(pg_temp.id('09'));
insert into _t values ('d1_limited', to_jsonb(public.current_staff_authorized('read_guest_inbox_limited', pg_temp.id('f1'))));
reset role;
select ok((select v = 'true'::jsonb from _t where k = 'c1_limited'), 'roles: the cleaner with the house is authorized for read_guest_inbox_limited');
select ok((select v = 'false'::jsonb from _t where k = 'c1_manage') and (select v = 'false'::jsonb from _t where k = 'c1_inbox'), 'roles: and the same cleaner is NOT authorized for manage_operations or manage_guest_inbox');
select ok((select v = 'false'::jsonb from _t where k = 'c1_other_house') and (select v = 'false'::jsonb from _t where k = 'c2_limited') and (select v = 'false'::jsonb from _t where k = 'd1_limited'), 'roles: a cleaner is refused on a house she does not have, without any house, and when disabled');

-- =============================================================================================================================================
-- 3. airbnb_guest_message_store_v1
-- =============================================================================================================================================
select pg_temp.as_service();
insert into _t values ('st_ok', to_jsonb(public.airbnb_guest_message_store_v1(pg_temp.id('f1'), pg_temp.id('a4'), 'zz-store-1', now(), 'Hello, what time can we check in?')));
insert into _t values ('st_dup', to_jsonb(public.airbnb_guest_message_store_v1(pg_temp.id('f1'), pg_temp.id('a4'), 'zz-store-1', now(), 'A different body, same Gmail id')));
insert into _t values ('st_pin', to_jsonb(public.airbnb_guest_message_store_v1(pg_temp.id('f1'), pg_temp.id('a4'), 'zz-store-2', now(), 'the pin is 4815 thanks')));
insert into _t values ('st_code', to_jsonb(public.airbnb_guest_message_store_v1(pg_temp.id('f1'), pg_temp.id('a4'), 'zz-store-3', now(), 'our door code is 2468')));
insert into _t values ('st_pass', to_jsonb(public.airbnb_guest_message_store_v1(pg_temp.id('f1'), pg_temp.id('a4'), 'zz-store-4', now(), 'what is the wifi password')));
insert into _t values ('st_pinword', to_jsonb(public.airbnb_guest_message_store_v1(pg_temp.id('f1'), pg_temp.id('a4'), 'zz-store-10', now(), 'PIN 1234')));
insert into _t values ('st_blank', to_jsonb(public.airbnb_guest_message_store_v1(pg_temp.id('f1'), pg_temp.id('a4'), 'zz-store-5', now(), E'  \n ')));
insert into _t values ('st_nores', to_jsonb(public.airbnb_guest_message_store_v1(pg_temp.id('f1'), pg_temp.id('fe'), 'zz-store-6', now(), 'no such reservation')));
insert into _t values ('st_wrongprop', to_jsonb(public.airbnb_guest_message_store_v1(pg_temp.id('f2'), pg_temp.id('a4'), 'zz-store-7', now(), 'reservation of another property')));
insert into _t values ('st_null', to_jsonb(public.airbnb_guest_message_store_v1(pg_temp.id('f1'), pg_temp.id('a4'), null, now(), 'no gmail id')));
insert into _t values ('st_long', to_jsonb(public.airbnb_guest_message_store_v1(pg_temp.id('f1'), pg_temp.id('a4'), 'zz-store-8', now(), repeat('long ', 600))));
insert into _t values ('st_price', to_jsonb(public.airbnb_guest_message_store_v1(pg_temp.id('f1'), pg_temp.id('a4'), 'zz-store-9', now(), 'Is PHP 1,691 per night right? We arrive at 3 pm.')));
reset role;
select ok((select v = 'true'::jsonb from _t where k = 'st_ok') and (select count(*) = 1 from public.airbnb_guest_messages where gmail_message_id = 'zz-store-1' and body_masked = 'Hello, what time can we check in?'), 'store: a clean message is stored once and answers true');
select ok((select v = 'false'::jsonb from _t where k = 'st_dup') and (select count(*) = 1 from public.airbnb_guest_messages where gmail_message_id = 'zz-store-1' and body_masked like 'Hello%'), 'store: a duplicate gmail_message_id answers false and keeps the first body');
select ok((select bool_and(v = 'false'::jsonb) from _t where k in ('st_pin', 'st_code', 'st_pinword')) and (select count(*) = 0 from public.airbnb_guest_messages where gmail_message_id in ('zz-store-2', 'zz-store-3', 'zz-store-10')),
          'store: a text with a pin number, a door code or "PIN 1234" is refused and not stored');
select ok((select v = 'true'::jsonb from _t where k = 'st_pass') and (select count(*) = 1 from public.airbnb_guest_messages where gmail_message_id = 'zz-store-4' and body_masked = 'what is the wifi password'),
          'store: a guest question holding only the word password is stored, so it reaches Honey');
select ok((select bool_and(v = 'false'::jsonb) from _t where k in ('st_blank', 'st_nores', 'st_wrongprop', 'st_null')) and (select count(*) = 0 from public.airbnb_guest_messages where gmail_message_id in ('zz-store-5', 'zz-store-6', 'zz-store-7')),
          'store: a blank text, an unknown reservation, another property''s reservation and a null id all answer false and store nothing');
select ok((select v = 'true'::jsonb from _t where k = 'st_long') and (select char_length(body_masked) = 2000 from public.airbnb_guest_messages where gmail_message_id = 'zz-store-8'), 'store: a text over 2000 characters is cut to 2000');
select ok((select v = 'true'::jsonb from _t where k = 'st_price'), 'store: a peso price and a clock time are not mistaken for a code');

-- =============================================================================================================================================
-- 4. s_inbox_recent_raw_v1: p1 (the main fixture)
-- =============================================================================================================================================
select pg_temp.as_service();
insert into _t select 'raw_p1', public.s_inbox_recent_raw_v1(pg_temp.id('f1'));
insert into _t select 'raw_p2', public.s_inbox_recent_raw_v1(pg_temp.id('f2'));
insert into _t select 'raw_p3', public.s_inbox_recent_raw_v1(pg_temp.id('f3'));
reset role;
select ok((select (v ->> 'ok')::boolean and (v ->> 'today')::date = pg_temp.today() from _t where k = 'raw_p1'), 'five-recent: ok, and today is the Manila date');
select ok((select jsonb_array_length(v -> 'stays') = 5 from _t where k = 'raw_p1'), 'five-recent: six candidate stays hold a thread, and the read returns at most five stays');
select ok((select array(select s ->> 'stay_key' from jsonb_array_elements(v -> 'stays') s) = array['a:' || pg_temp.id('a1'), 'b:' || pg_temp.id('b1'), 'b:' || pg_temp.id('b2'), 'a:' || pg_temp.id('a2'), 'b:' || pg_temp.id('b3')]
             from _t where k = 'raw_p1'), 'five-recent: in-house first, then arrivals nearest first (T+2, T+6, T+10, T+13)');
select ok((select not (v::text like '%' || pg_temp.id('b4')::text || '%') and not (v::text like '%d4 hello%') from _t where k = 'raw_p1'), 'five-recent: the sixth stay (left 4 days ago) is cut');
select ok((select array(select (s ->> 'bucket')::int from jsonb_array_elements(v -> 'stays') s) = array[1, 2, 2, 2, 2] from _t where k = 'raw_p1'), 'five-recent: buckets are 1 in-house, 2 arriving');
select ok((select not (v::text like '%unbound name match%') and not (v::text like '%zz-unbound%') and not (v::text like '%garbage flow%') and not (v::text like '%zz-p-d5%') from _t where k = 'raw_p1'),
          'five-recent: a thread with no booking_flow, a garbage booking_flow and a pending inquiry''s thread never reach Honey, even with the same guest name');
select ok((select not (v::text like '%lost thread%') and not (v::text like '%' || pg_temp.id('d2')::text || '%') from _t where k = 'raw_p1'), 'five-recent: a guide thread whose calendar row does not exist is excluded');
select ok((select not (v::text like '%cancelled hello%') and not (v::text like '%' || pg_temp.id('a3')::text || '%') from _t where k = 'raw_p1'), 'five-recent: a cancelled Airbnb stay is excluded with its messages');
select ok((select s ->> 'first_name' = 'Zz' and s ->> 'source' = 'airbnb' and (s ->> 'checkin_date')::date = pg_temp.today() - 1 and (s ->> 'has_booking')::boolean
             from _t, jsonb_array_elements(v -> 'stays') s where k = 'raw_p1' and s ->> 'stay_key' = 'a:' || pg_temp.id('a1')), 'five-recent: a stay carries the guest''s first name, source, dates and has_booking');
select ok((select jsonb_array_length(t -> 'turns') = 8 and t ->> 'channel' = 'airbnb' and t -> 'turns' -> 0 ->> 'text' = 'a3' and t -> 'turns' -> 7 ->> 'text' = 'a10'
                   and not exists (select 1 from jsonb_array_elements(t -> 'turns') x where x ->> 'from' <> 'guest')
             from _t, jsonb_array_elements(v -> 'stays') s, jsonb_array_elements(s -> 'threads') t where k = 'raw_p1' and s ->> 'stay_key' = 'a:' || pg_temp.id('a1')),
          'five-recent: an Airbnb thread keeps the newest 8 of its 10 turns, oldest first, guest turns only');
select ok((select jsonb_array_length(t -> 'turns') = 8 and t ->> 'channel' = 'messenger' and t ->> 'thread_ref' = 'zz-p-d1' and t -> 'turns' -> 0 ->> 'text' = 'm3' and t -> 'turns' -> 7 ->> 'text' = 'm10'
                   and (t ->> 'last_host_at')::timestamptz = '2026-11-20T01:00:00Z'::timestamptz and (t ->> 'open_handoffs')::int = 1
             from _t, jsonb_array_elements(v -> 'stays') s, jsonb_array_elements(s -> 'threads') t where k = 'raw_p1' and s ->> 'stay_key' = 'b:' || pg_temp.id('b1') and t ->> 'channel' = 'messenger'),
          'five-recent: a Messenger thread bound by booking_flow.booking_id keeps 8 turns, last_host_at and the one open hand-off (the sent one is not counted)');
select ok((select (select count(*) from jsonb_array_elements(t -> 'turns') x where x ->> 'from' = 'guest') = 4 and (select count(*) from jsonb_array_elements(t -> 'turns') x where x ->> 'from' = 'host') = 4
                   and (select count(*) from jsonb_array_elements(t -> 'turns') x where x ->> 'role' = 'bot') >= 1
             from _t, jsonb_array_elements(v -> 'stays') s, jsonb_array_elements(s -> 'threads') t where k = 'raw_p1' and s ->> 'stay_key' = 'b:' || pg_temp.id('b1') and t ->> 'channel' = 'messenger'),
          'five-recent: Messenger roles map to guest or host, and the raw role stays beside it');
select ok((select t -> 'turns' -> 0 ->> 'text' = 'g-hello' and t -> 'turns' -> 0 ->> 'from' = 'guest' and t -> 'turns' -> 1 ->> 'text' = 'g-reply' and t -> 'turns' -> 1 ->> 'from' = 'host'
                   and (t ->> 'last_host_at') is not null and (t ->> 'open_handoffs')::int = 0
             from _t, jsonb_array_elements(v -> 'stays') s, jsonb_array_elements(s -> 'threads') t where k = 'raw_p1' and s ->> 'stay_key' = 'b:' || pg_temp.id('b1') and t ->> 'channel' = 'guide'),
          'five-recent: a guide thread attaches through guide_threads.calendar_event_id to the direct stay, staff turns read as host');
select ok((select jsonb_array_length(s -> 'threads') = 2 from _t, jsonb_array_elements(v -> 'stays') s where k = 'raw_p1' and s ->> 'stay_key' = 'b:' || pg_temp.id('b1')), 'five-recent: the direct stay D1 holds exactly its Messenger and its guide thread');
select ok((select jsonb_array_length(v -> 'stays') = 3 from _t where k = 'raw_p2')
      and (select array(select s ->> 'stay_key' from jsonb_array_elements(v -> 'stays') s) = array['a:' || pg_temp.id('e1'), 'a:' || pg_temp.id('e2'), 'a:' || pg_temp.id('e4')] from _t where k = 'raw_p2'),
          'five-recent: in-house, arriving in 14 days and left 7 days ago are kept; arriving in 15 days and left 8 days ago are not');
select ok((select jsonb_array_length(v -> 'stays') = 1 and v -> 'stays' -> 0 ->> 'source' = 'guide' and v -> 'stays' -> 0 ->> 'stay_key' = 'g:' || pg_temp.id('c3') and v -> 'stays' -> 0 -> 'threads' -> 0 -> 'turns' -> 0 ->> 'text' = 'solo hello'
             from _t where k = 'raw_p3'), 'five-recent: a guide-only stay (no booking behind it) is its own stay, with dates from its calendar row');
select ok((select (v -> 'stays' -> 0 ->> 'has_booking')::boolean = false and (v -> 'stays' -> 0 -> 'threads' -> 0 ->> 'has_booking')::boolean = false from _t where k = 'raw_p3')
      and (select bool_and((s ->> 'has_booking')::boolean and (t ->> 'has_booking')::boolean) from _t, jsonb_array_elements(v -> 'stays') s, jsonb_array_elements(s -> 'threads') t where k = 'raw_p1'),
          'five-recent: has_booking is false on a guide-only stay and its thread, true on every stay and thread that has a booking');
-- the DIRECT: mirror row of a direct booking is not a second (Airbnb) stay: one stay holds that guest's Messenger and guide threads
select pg_temp.as_service();
insert into _t select 'raw_p4', public.s_inbox_recent_raw_v1(pg_temp.id('f4'));
reset role;
select ok((select jsonb_array_length(v -> 'stays') = 1 and v -> 'stays' -> 0 ->> 'stay_key' = 'b:' || pg_temp.id('b6') and v -> 'stays' -> 0 ->> 'source' = 'direct'
                  and jsonb_array_length(v -> 'stays' -> 0 -> 'threads') = 2
                  and (select array_agg(t ->> 'channel' order by t ->> 'channel') from jsonb_array_elements(v -> 'stays' -> 0 -> 'threads') t) = array['guide', 'messenger']
                  and not (v::text like '%' || pg_temp.id('a5')::text || '%')
             from _t where k = 'raw_p4'), 'five-recent: a confirmed direct booking and its DIRECT: mirror reservation are one stay holding its Messenger and guide threads');
select pg_temp.as_service();
insert into _t select 'raw_none', public.s_inbox_recent_raw_v1(pg_temp.id('fd'));
insert into _t select 'raw_null', public.s_inbox_recent_raw_v1(null);
reset role;
select ok((select v = jsonb_build_object('ok', true, 'today', to_char(pg_temp.today(), 'YYYY-MM-DD'), 'stays', '[]'::jsonb) from _t where k = 'raw_none')
      and (select jsonb_array_length(v -> 'stays') = 0 from _t where k = 'raw_null'), 'five-recent: a property with no stays, and a null property, answer an empty list');

-- a stay with checkout today still counts (left today = within 7 days); a stay checking in today is in-house
insert into public.airbnb_reservations(id, property_id, confirmation_code, status, guest_name, checkin_date, checkout_date) values
  (pg_temp.id('e6'), pg_temp.id('f3'), 'ZZINBOX16', 'confirmed', 'Zz Today In', pg_temp.today(), pg_temp.today() + 1),
  (pg_temp.id('e7'), pg_temp.id('f3'), 'ZZINBOX17', 'completed', 'Zz Today Out', pg_temp.today() - 2, pg_temp.today());
insert into public.airbnb_guest_messages(property_id, reservation_id, gmail_message_id, sent_at, body_masked) values
  (pg_temp.id('f3'), pg_temp.id('e6'), 'zz-gm-e6', now(), 'in today'), (pg_temp.id('f3'), pg_temp.id('e7'), 'zz-gm-e7', now(), 'out today');
select pg_temp.as_service();
insert into _t select 'raw_p3b', public.s_inbox_recent_raw_v1(pg_temp.id('f3'));
reset role;
select ok((select (select (s ->> 'bucket')::int from jsonb_array_elements(v -> 'stays') s where s ->> 'stay_key' = 'a:' || pg_temp.id('e6')) = 1
              and (select (s ->> 'bucket')::int from jsonb_array_elements(v -> 'stays') s where s ->> 'stay_key' = 'a:' || pg_temp.id('e7')) = 3 from _t where k = 'raw_p3b'),
          'five-recent: checking in today is in-house; checking out today counts as left');

-- =============================================================================================================================================
-- 5. log_cassy_draft_v1
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('03'));
insert into _t values ('lg_ok', pg_temp.try($$select to_jsonb(public.log_cassy_draft_v1('messenger', 'reply', 'Zz Dana', 'drafted', null, null)::text)$$));
insert into _t values ('lg_copied', pg_temp.try($$select to_jsonb(public.log_cassy_draft_v1('guide', 'ack', null, 'copied', true, 42)::text)$$));
insert into _t values ('lg_bad_action', pg_temp.try($$select to_jsonb(public.log_cassy_draft_v1('messenger', 'reply', null, 'deleted', null, null)::text)$$));
insert into _t values ('lg_bad_channel', pg_temp.try($$select to_jsonb(public.log_cassy_draft_v1('sms', 'reply', null, 'sent', null, null)::text)$$));
insert into _t values ('lg_bad_need', pg_temp.try($$select to_jsonb(public.log_cassy_draft_v1('airbnb', 'maybe', null, 'sent', null, null)::text)$$));
insert into _t values ('lg_null_action', pg_temp.try($$select to_jsonb(public.log_cassy_draft_v1('airbnb', 'reply', null, null, null, null)::text)$$));
insert into _t values ('lg_secret_label', pg_temp.try($$select to_jsonb(public.log_cassy_draft_v1('airbnb', 'reply', 'door code 4815', 'sent', false, -5)::text)$$));
insert into _t values ('lg_long_label', pg_temp.try($$select to_jsonb(public.log_cassy_draft_v1('airbnb', 'urgent', repeat('x', 100), 'sent', false, 99999999)::text)$$));
reset role;
select pg_temp.as_user(pg_temp.id('0a'));
insert into _t values ('lg_nostaff', pg_temp.try($$select to_jsonb(public.log_cassy_draft_v1('messenger', 'reply', null, 'drafted', null, null)::text)$$));
reset role;
select pg_temp.as_user(pg_temp.id('09'));
insert into _t values ('lg_disabled', pg_temp.try($$select to_jsonb(public.log_cassy_draft_v1('messenger', 'reply', null, 'drafted', null, null)::text)$$));
reset role;
select pg_temp.as_anon();
insert into _t values ('lg_anon', pg_temp.try($$select to_jsonb(public.log_cassy_draft_v1('messenger', 'reply', null, 'drafted', null, null)::text)$$));
reset role;
select ok((select v = '""'::jsonb from _t where k = 'lg_ok') and (select v = '""'::jsonb from _t where k = 'lg_copied')
      and (select count(*) = 1 from public.cassy_draft_log where staff_role = 'cleaner' and channel = 'messenger' and need = 'reply' and label = 'Zz Dana' and action = 'drafted' and edited is null and wait_seconds is null)
      and (select count(*) = 1 from public.cassy_draft_log where channel = 'guide' and action = 'copied' and edited and wait_seconds = 42 and label is null), 'log: a cleaner logs drafted and copied; the row carries role, channel, need, label, action, edited and wait');
select ok((select v ->> 'err' = '22023' and v ->> 'msg' like '%bad action%' from _t where k = 'lg_bad_action') and (select v ->> 'err' = '22023' from _t where k = 'lg_null_action'), 'log: a bad action (or a null one) is rejected with 22023');
select ok((select v ->> 'err' = '22023' from _t where k = 'lg_bad_channel') and (select v ->> 'err' = '22023' from _t where k = 'lg_bad_need'), 'log: a bad channel or a bad need is rejected with 22023');
select ok((select count(*) = 0 from public.cassy_draft_log where channel = 'airbnb' and (action is null or need = 'maybe')) and (select count(*) = 4 from public.cassy_draft_log), 'log: the rejected calls wrote nothing (four valid calls, four rows)');
select ok((select label is null and wait_seconds is null from public.cassy_draft_log where channel = 'airbnb' and need = 'reply'), 'log: a label that trips the code backstop is dropped and a negative wait is stored as null');
select ok((select char_length(label) = 40 and wait_seconds = 604800 from public.cassy_draft_log where channel = 'airbnb' and need = 'urgent'), 'log: a long label is cut to 40 characters and the wait is capped at a week');
select ok((select v ->> 'err' = '42501' from _t where k = 'lg_nostaff') and (select v ->> 'err' = '42501' from _t where k = 'lg_disabled') and (select v ->> 'err' = '42501' from _t where k = 'lg_anon'),
          'log: a signed-in user with no staff profile, a disabled profile and anon are refused (42501)');
select ok(not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'cassy_draft_log' and column_name ~* '(text|body|psid|thread|message|guest)'), 'log: the table has no column for guest text or a thread id');

-- per-user cap: 200 rows an hour per signed-in user; past it the call is dropped (no error, no row) and another user is not affected
insert into public.cassy_draft_log(user_id, staff_role, channel, need, action, wait_seconds)
select pg_temp.id('03'), 'cleaner', 'guide', 'ack', 'drafted', 777777 from generate_series(1, 200 - (select count(*) from public.cassy_draft_log where user_id = pg_temp.id('03')));
select pg_temp.as_user(pg_temp.id('03'));
insert into _t values ('lg_cap_03', pg_temp.try($$select to_jsonb(public.log_cassy_draft_v1('messenger', 'reply', null, 'drafted', null, null)::text)$$));
reset role;
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('lg_cap_02', pg_temp.try($$select to_jsonb(public.log_cassy_draft_v1('messenger', 'reply', null, 'drafted', null, null)::text)$$));
reset role;
select ok((select v = '""'::jsonb from _t where k = 'lg_cap_03') and (select count(*) = 200 from public.cassy_draft_log where user_id = pg_temp.id('03'))
      and (select v = '""'::jsonb from _t where k = 'lg_cap_02') and (select count(*) = 1 from public.cassy_draft_log where user_id = pg_temp.id('02')),
          'log: past 200 rows an hour a user''s next call is dropped without error, and another user still logs');
delete from public.cassy_draft_log where wait_seconds = 777777 or user_id = pg_temp.id('02');

-- =============================================================================================================================================
-- 6. Reply templates: seed
-- =============================================================================================================================================
select ok(pg_temp.no_prod() or ((select count(*) = 13 from public.reply_templates where property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' and airbnb_key is not null and archived_at is null)), 'seed: 13 templates for the Cascade property, each with its airbnb_key');
select ok((select count(*) = 0 from public.reply_templates r where public.s_reply_template_secret_kind_v1(r.body_airbnb) is not null or public.s_reply_template_secret_kind_v1(r.body_messenger) is not null or public.s_reply_template_secret_kind_v1(r.title) is not null),
          'seed: no seeded text holds a PIN, the Wi-Fi password or a phone number');
select ok((select count(*) = 0 from public.reply_templates r where public.s_reply_template_unknown_placeholder_v1(r.body_airbnb) is not null or public.s_reply_template_unknown_placeholder_v1(r.body_messenger) is not null),
          'seed: every placeholder in the seed is on the closed list');
select ok((select count(*) = 0 from public.reply_templates r where r.airbnb_key is not null and (r.body_airbnb ~ '[0-9]{4}' or coalesce(r.body_messenger, '') ~ '[0-9]{4}')), 'seed: no run of four or more digits in any seeded body (no code, no phone number)');
select ok((select count(*) = 0 from public.reply_templates r where r.body_airbnb ~* '\{booking_link\}'), 'seed: no Airbnb body holds {booking_link}');
select ok(pg_temp.no_prod() or ((select body_messenger = '' and body_airbnb is not null from public.reply_templates where airbnb_key = 'guest_review')), 'seed: Guest Review has no Messenger version (empty) and keeps its Airbnb text');
select ok(pg_temp.no_prod() or ((select count(*) = 4 from public.reply_templates where airbnb_key in ('booking_confirmation', 'door_code', 'last_minute', 'after_departure') and nullif(body_messenger, '') is not null)), 'seed: four templates have their own Messenger text (confirmation, door code, last minute, after departure)');
select ok(pg_temp.no_prod() or ((select count(*) = 8 from public.reply_templates where airbnb_key is not null and body_messenger is null)), 'seed: eight follow the Airbnb text on Messenger');
select ok(pg_temp.no_prod() or ((select max(char_length(coalesce(nullif(body_messenger, ''), case when body_messenger is null then body_airbnb end))) <= 1900 from public.reply_templates where airbnb_key is not null and body_messenger is distinct from '')), 'seed: every Messenger text, own or following Airbnb, fits the 1900-character limit');
select ok(pg_temp.no_prod() or ((select position('five (5) gallons' in body_airbnb) > 0 and position('two (5)' in body_airbnb) = 0 from public.reply_templates where airbnb_key = 'water_advisory')
      and (select position('Cascade Hideaway' in body_airbnb) > 0 and position('Cascades' in body_airbnb) = 0 from public.reply_templates where airbnb_key = 'door_code')
      and (select position('laptops, fans' in body_airbnb) > 0 and title = 'Power interruption' and position('{first_name}' in body_airbnb) > 0 from public.reply_templates where airbnb_key = 'block_out')
      and (select position('Hello {first_name}!' in body_airbnb) > 0 from public.reply_templates where airbnb_key = 'three_guest_underbed')
      and (select position('{checkout_time}' in body_airbnb) > 0 and position('12:00' in body_airbnb) = 0 from public.reply_templates where airbnb_key = 'checkout_reminder')), 'seed: the approved typo fixes and placeholder swaps are in');
select ok(pg_temp.no_prod() or ((select position('{door_pin}' in body_airbnb) > 0 and position('{door_pin}' in body_messenger) > 0 and position('{wifi_password}' in body_airbnb) > 0 from public.reply_templates where airbnb_key = 'door_code')
      and (select position('{wifi_name}' in body_airbnb) > 0 and position('{wifi_password}' in body_airbnb) > 0 from public.reply_templates where airbnb_key = 'wifi')), 'seed: the door code and Wi-Fi templates use {door_pin}, {wifi_name} and {wifi_password}');
select ok(pg_temp.no_prod() or ((select position('last 4 digits of the number you gave us' in body_messenger) > 0 and position('Airbnb contact number' in body_messenger) = 0 from public.reply_templates where airbnb_key = 'door_code')), 'seed: the Messenger door code text no longer mentions the Airbnb contact number');
select ok(pg_temp.no_prod() or ((select position('{balance_line}' in body_messenger) > 0 and position('{paid}' in body_messenger) > 0 and position('{paid}' in body_airbnb) = 0 from public.reply_templates where airbnb_key = 'booking_confirmation')), 'seed: the Messenger confirmation carries the payment lines, the Airbnb one does not');
select ok(pg_temp.no_prod() or ((select position('{booking_link}' in body_messenger) > 0 from public.reply_templates where airbnb_key = 'after_departure')), 'seed: the Messenger After Departure offers {booking_link}');
select ok(pg_temp.no_prod() or ((select count(distinct sort) = 13 and min(sort) = 1 and max(sort) = 13 from public.reply_templates where airbnb_key is not null and property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd')), 'seed: sorted 1 to 13 in the Airbnb order');

-- =============================================================================================================================================
-- 7. Reply templates: list / save / archive (the seed belongs to the default property; the owner reads it, the others read their own house)
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('ls_air', public.list_reply_templates_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'airbnb'));
insert into _t values ('ls_msg', public.list_reply_templates_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'messenger'));
insert into _t values ('ls_bad', pg_temp.try($$select public.list_reply_templates_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'sms')$$));
reset role;
select ok(pg_temp.no_prod() or ((select jsonb_array_length(v) = 13 from _t where k = 'ls_air') and (select jsonb_array_length(v) = 12 from _t where k = 'ls_msg')), 'list: 13 templates for Airbnb and 12 for Messenger (Guest Review is hidden there)');
select ok(pg_temp.no_prod() or ((select not exists (select 1 from jsonb_array_elements(v) e where e ->> 'title' = 'Guest Review') from _t where k = 'ls_msg') and (select exists (select 1 from jsonb_array_elements(v) e where e ->> 'title' = 'Guest Review') from _t where k = 'ls_air')), 'list: Guest Review is on the Airbnb list and not on the Messenger one');
select ok(pg_temp.no_prod() or ((select e ->> 'body' = (select body_airbnb from public.reply_templates where airbnb_key = 'pre_arrival_welcome') and (e ->> 'follows_airbnb')::boolean from _t, jsonb_array_elements(v) e where k = 'ls_msg' and e ->> 'airbnb_key' = 'pre_arrival_welcome')),
          'list: a Messenger template with no own text falls back to the Airbnb body and says so (follows_airbnb)');
select ok(pg_temp.no_prod() or ((select e ->> 'body' = (select body_messenger from public.reply_templates where airbnb_key = 'booking_confirmation') and not (e ->> 'follows_airbnb')::boolean from _t, jsonb_array_elements(v) e where k = 'ls_msg' and e ->> 'airbnb_key' = 'booking_confirmation')
      and (select not (e ->> 'follows_airbnb')::boolean and e ->> 'body' = (select body_airbnb from public.reply_templates where airbnb_key = 'booking_confirmation') from _t, jsonb_array_elements(v) e where k = 'ls_air' and e ->> 'airbnb_key' = 'booking_confirmation')),
          'list: a template with its own Messenger text returns it on Messenger and the Airbnb text on Airbnb');
select ok(pg_temp.no_prod() or ((select array(select e ->> 'airbnb_key' from jsonb_array_elements(v) e order by (e ->> 'sort')::int limit 3) = array['booking_confirmation', 'pre_arrival_welcome', 'door_code'] from _t where k = 'ls_air')
      and (select (e ? 'id') and (e ? 'title') and (e ? 'body') and (e ? 'stage') and (e ? 'lang') and (e ? 'sort') and (e ? 'version') and (e ? 'follows_airbnb') and (e ? 'airbnb_key') and (e ? 'airbnb_schedule') and (e ? 'airbnb_checked_on') from _t, jsonb_array_elements(v) e where k = 'ls_air' limit 1)),
          'list: sorted by sort, and each row carries id, title, body, stage, lang, sort, version, follows_airbnb, airbnb_key, airbnb_schedule and airbnb_checked_on');
select ok((select v ->> 'err' = '22023' from _t where k = 'ls_bad'), 'list: a platform other than airbnb or messenger is rejected (22023)');

insert into _t values ('wifi_id', to_jsonb((select id from public.reply_templates where airbnb_key = 'wifi')));
select pg_temp.as_user(pg_temp.id('03'));
insert into _t values ('ls_cleaner', pg_temp.try(format('select public.list_reply_templates_v1(%L, %L)', pg_temp.id('f1'), 'messenger')));
insert into _t values ('sv_cleaner', public.save_reply_template_v1(null, pg_temp.id('f1'), 'Zz cleaner try', 'Hello {first_name}', null, 'booked', 'en', 1, null));
insert into _t values ('ar_cleaner', public.archive_reply_template_v1((select (v #>> '{}')::uuid from _t where k = 'wifi_id'), 1));
reset role;
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('ls_c2', pg_temp.try(format('select public.list_reply_templates_v1(%L, %L)', pg_temp.id('f1'), 'messenger')));
reset role;
select pg_temp.as_user(pg_temp.id('0a'));
insert into _t values ('ls_x1', pg_temp.try(format('select public.list_reply_templates_v1(%L, %L)', pg_temp.id('f1'), 'messenger')));
reset role;
select pg_temp.as_anon();
insert into _t values ('ls_anon', pg_temp.try(format('select public.list_reply_templates_v1(%L, %L)', pg_temp.id('f1'), 'messenger')));
reset role;
select ok((select jsonb_typeof(v) = 'array' from _t where k = 'ls_cleaner'), 'list: a cleaner with the house can list templates');
select ok((select v = '{"ok": false, "outcome": "denied"}'::jsonb from _t where k = 'sv_cleaner') and (select v = '{"ok": false, "outcome": "denied"}'::jsonb from _t where k = 'ar_cleaner')
      and (select count(*) = 0 from public.reply_templates where title = 'Zz cleaner try') and (select count(*) = case when pg_temp.no_prod() then 0 else 13 end from public.reply_templates where airbnb_key is not null and archived_at is null), 'save: a cleaner can list but is denied save and archive, and nothing changes');
select ok((select v ->> 'err' = '42501' from _t where k = 'ls_c2') and (select v ->> 'err' = '42501' from _t where k = 'ls_x1') and (select v ->> 'err' = '42501' from _t where k = 'ls_anon'), 'list: a cleaner without the house, a user with no profile and anon are refused (42501)');

-- save as the owner on the fixture property p1
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('sv_new', public.save_reply_template_v1(null, pg_temp.id('f1'), '  Zz Hello  ', 'Hello {first_name}, your check-in is {checkin_date} at {checkin_time}.', null, 'booked', 'en', 5, null));
reset role;
select ok((select (v ->> 'ok')::boolean and v ->> 'outcome' = 'saved' and (v ->> 'version')::int = 1 and v ->> 'id' is not null from _t where k = 'sv_new')
      and (select title = 'Zz Hello' and body_messenger is null and updated_by = pg_temp.id('01') from public.reply_templates where id = (select (v ->> 'id')::uuid from _t where k = 'sv_new')), 'save: the owner creates a template at version 1 (title trimmed, updated_by set)');
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('sv_upd', public.save_reply_template_v1((select (v ->> 'id')::uuid from _t where k = 'sv_new'), pg_temp.id('f1'), 'Zz Hello 2', 'Hello {first_name}, see you on {checkin_date}.', 'Hi {first_name}, see you on {checkin_date}.', 'booked', 'en', 5, 1));
insert into _t values ('sv_stale', public.save_reply_template_v1((select (v ->> 'id')::uuid from _t where k = 'sv_new'), pg_temp.id('f1'), 'Zz Hello stale', 'Stale body {first_name}', null, 'booked', 'en', 5, 1));
reset role;
select ok((select (v ->> 'ok')::boolean and v ->> 'outcome' = 'saved' and (v ->> 'version')::int = 2 from _t where k = 'sv_upd'), 'save: an update at the expected version saves and moves to version 2');
select ok((select not (v ->> 'ok')::boolean and v ->> 'outcome' = 'version_conflict' and (v -> 'current' ->> 'version')::int = 2 and v -> 'current' ->> 'title' = 'Zz Hello 2' from _t where k = 'sv_stale')
      and (select title = 'Zz Hello 2' and version = 2 from public.reply_templates where id = (select (v ->> 'id')::uuid from _t where k = 'sv_new')), 'save: a stale expected_version answers version_conflict with the current row and changes nothing');
insert into public.app_settings(key, value) values ('wifi_password', '"Zz-Wifi-Pass-7731"'::jsonb) on conflict (key) do update set value = excluded.value;
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('sv_pin', public.save_reply_template_v1(null, pg_temp.id('f1'), 'Zz pin', 'Your PIN 1234 is ready', null, 'booked', 'en', 1, null));
insert into _t values ('sv_pin2', public.save_reply_template_v1(null, pg_temp.id('f1'), 'Zz pin2', 'Hello', 'door pin: 56789012', 'booked', 'en', 1, null));
insert into _t values ('sv_wifi', public.save_reply_template_v1(null, pg_temp.id('f1'), 'Zz wifi', 'Use Zz-Wifi-Pass-7731 to connect', null, 'booked', 'en', 1, null));
insert into _t values ('sv_phone', public.save_reply_template_v1(null, pg_temp.id('f1'), 'Zz phone', 'Send payment to 0917 123 4567', null, 'booked', 'en', 1, null));
insert into _t values ('sv_phone2', public.save_reply_template_v1(null, pg_temp.id('f1'), 'Zz phone2', 'Call +63 917-123-4567', null, 'booked', 'en', 1, null));
insert into _t values ('sv_link', public.save_reply_template_v1(null, pg_temp.id('f1'), 'Zz link', 'Book again at {booking_link}', null, 'checked_out', 'en', 1, null));
insert into _t values ('sv_link_ok', public.save_reply_template_v1(null, pg_temp.id('f1'), 'Zz link ok', null, 'Book again at {booking_link}', 'checked_out', 'en', 1, null));
insert into _t values ('sv_unknown', public.save_reply_template_v1(null, pg_temp.id('f1'), 'Zz unknown', 'Your room is {room_number}', null, 'booked', 'en', 1, null));
insert into _t values ('sv_unknown2', public.save_reply_template_v1(null, pg_temp.id('f1'), 'Zz unknown2', 'Hello', 'Dear {Guest_Name}', 'booked', 'en', 1, null));
insert into _t values ('sv_empty', public.save_reply_template_v1(null, pg_temp.id('f1'), '   ', 'Hello', null, 'booked', 'en', 1, null));
insert into _t values ('sv_nobody', public.save_reply_template_v1(null, pg_temp.id('f1'), 'Zz nobody', '  ', null, 'booked', 'en', 1, null));
insert into _t values ('sv_msg_empty', public.save_reply_template_v1(null, pg_temp.id('f1'), 'Zz msg empty', null, '', 'booked', 'en', 1, null));
insert into _t values ('sv_stage', public.save_reply_template_v1(null, pg_temp.id('f1'), 'Zz stage', 'Hello', null, 'sleeping', 'en', 1, null));
insert into _t values ('sv_lang', public.save_reply_template_v1(null, pg_temp.id('f1'), 'Zz lang', 'Hello', null, 'booked', 'fr', 1, null));
insert into _t values ('sv_long_msg', public.save_reply_template_v1(null, pg_temp.id('f1'), 'Zz long', null, repeat('m', 1901), 'booked', 'en', 1, null));
insert into _t values ('sv_pin_ph', public.save_reply_template_v1(null, pg_temp.id('f1'), 'Zz pin placeholder', 'Your PIN is {door_pin} and Wi-Fi is {wifi_name} / {wifi_password}', null, 'booked', 'en', 1, null));
insert into _t values ('sv_no_id', public.save_reply_template_v1(pg_temp.id('fc'), pg_temp.id('f1'), 'Zz ghost', 'Hello', null, 'booked', 'en', 1, 1));
reset role;
select ok((select v ->> 'outcome' = 'secret_in_text' and v ->> 'kind' = 'pin' from _t where k = 'sv_pin') and (select v ->> 'outcome' = 'secret_in_text' and v ->> 'kind' = 'pin' from _t where k = 'sv_pin2'), 'save: "PIN 1234" in either body is refused as secret_in_text / pin');
select ok((select v ->> 'outcome' = 'secret_in_text' and v ->> 'kind' = 'wifi_password' from _t where k = 'sv_wifi') and (select not (v::text like '%7731%') from _t where k = 'sv_wifi'), 'save: a body holding the live Wi-Fi password is refused (kind wifi_password) and the answer never echoes it');
select ok((select v ->> 'outcome' = 'secret_in_text' and v ->> 'kind' = 'account_number' from _t where k = 'sv_phone') and (select v ->> 'outcome' = 'secret_in_text' and v ->> 'kind' = 'account_number' from _t where k = 'sv_phone2'), 'save: a Philippine mobile or GCash number is refused (account_number)');
select ok((select v ->> 'outcome' = 'airbnb_forbidden_placeholder' and v ->> 'name' = 'booking_link' from _t where k = 'sv_link') and (select (v ->> 'ok')::boolean from _t where k = 'sv_link_ok'), 'save: {booking_link} in the Airbnb body is refused; in the Messenger body it saves');
select ok((select v ->> 'outcome' = 'unknown_placeholder' and v ->> 'name' = 'room_number' from _t where k = 'sv_unknown') and (select v ->> 'outcome' = 'unknown_placeholder' and v ->> 'name' = 'Guest_Name' from _t where k = 'sv_unknown2'), 'save: a placeholder off the closed list is refused with its name');
select ok((select bool_and(v ->> 'outcome' = 'invalid_input' and not (v ->> 'ok')::boolean) from _t where k in ('sv_empty', 'sv_nobody', 'sv_msg_empty', 'sv_stage', 'sv_lang', 'sv_long_msg', 'sv_no_id')), 'save: an empty title, no body (or an empty Messenger body alone), a bad stage or language, a Messenger body over 1900 and an unknown id are invalid_input');
select ok((select (v ->> 'ok')::boolean and v ->> 'outcome' = 'saved' from _t where k = 'sv_pin_ph'), 'save: the {door_pin}, {wifi_name} and {wifi_password} placeholders are allowed (the PIN is typed at send time)');
select ok((select count(*) = 0 from public.reply_templates where title in ('Zz pin', 'Zz pin2', 'Zz wifi', 'Zz phone', 'Zz phone2', 'Zz link', 'Zz unknown', 'Zz unknown2', 'Zz stage', 'Zz lang', 'Zz long', 'Zz ghost', 'Zz msg empty')), 'save: no refused save wrote a row');
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('sv_admin', public.save_reply_template_v1(null, pg_temp.id('f1'), 'Zz admin', 'Hello {first_name}', null, 'staying', 'tl', 3, null));
insert into _t values ('sv_admin_p2', public.save_reply_template_v1(null, pg_temp.id('f2'), 'Zz admin elsewhere', 'Hello', null, 'staying', 'en', 3, null));
reset role;
select ok((select (v ->> 'ok')::boolean from _t where k = 'sv_admin') and (select v ->> 'outcome' = 'denied' from _t where k = 'sv_admin_p2'), 'save: an admin saves on her house and is denied on a house she does not have');

-- list on p1 shows the new templates (archived ones drop out); archive
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('ar_stale', public.archive_reply_template_v1((select (v ->> 'id')::uuid from _t where k = 'sv_new'), 1));
insert into _t values ('ar_ok', public.archive_reply_template_v1((select (v ->> 'id')::uuid from _t where k = 'sv_new'), 2));
insert into _t values ('ar_ghost', public.archive_reply_template_v1(pg_temp.id('fc'), 1));
insert into _t values ('ls_p1', public.list_reply_templates_v1(pg_temp.id('f1'), 'airbnb'));
reset role;
select ok((select v ->> 'outcome' = 'version_conflict' and not (v ->> 'ok')::boolean from _t where k = 'ar_stale') and (select v ->> 'outcome' = 'archived' and (v ->> 'ok')::boolean from _t where k = 'ar_ok')
      and (select v ->> 'outcome' = 'invalid_input' from _t where k = 'ar_ghost'), 'archive: a stale version conflicts, the right version archives, an unknown id is invalid_input');
select ok((select archived_at is not null and version = 3 from public.reply_templates where id = (select (v ->> 'id')::uuid from _t where k = 'sv_new'))
      and (select not exists (select 1 from jsonb_array_elements(v) e where e ->> 'title' = 'Zz Hello 2') and exists (select 1 from jsonb_array_elements(v) e where e ->> 'title' = 'Zz admin') from _t where k = 'ls_p1'), 'archive: the template is hidden from the list and its version moved to 3');
select pg_temp.as_user(pg_temp.id('0a'));
insert into _t values ('ar_x1', public.archive_reply_template_v1((select (v #>> '{}')::uuid from _t where k = 'wifi_id'), 1));
insert into _t values ('ar_x1_ghost', public.archive_reply_template_v1(pg_temp.id('fc'), 1));
reset role;
select ok((select v ->> 'outcome' = 'denied' from _t where k = 'ar_x1') and (select v ->> 'outcome' = 'denied' from _t where k = 'ar_x1_ghost'), 'archive: a user with no staff profile is denied, even for an unknown id');

-- =============================================================================================================================================
-- 8. Nightly retention
-- =============================================================================================================================================
insert into public.airbnb_guest_messages(property_id, reservation_id, gmail_message_id, sent_at, body_masked, created_at) values
  (pg_temp.id('f1'), pg_temp.id('a2'), 'zz-old-1', now() - interval '200 days', 'old one', now() - interval '200 days'),
  (pg_temp.id('f1'), pg_temp.id('a2'), 'zz-old-2', now() - interval '181 days', 'old two', now() - interval '181 days'),
  (pg_temp.id('f1'), pg_temp.id('a2'), 'zz-new-1', now() - interval '179 days', 'new one', now() - interval '179 days');
insert into public.cassy_draft_log(at, staff_role, channel, need, action) values
  (now() - interval '200 days', 'cleaner', 'messenger', 'reply', 'drafted'), (now() - interval '179 days', 'cleaner', 'messenger', 'reply', 'drafted');
select ok(public.guest_retention_nightly_v1() >= 3, 'retention: the nightly job reports at least the three rows it deleted from the new tables');
select ok((select count(*) = 0 from public.airbnb_guest_messages where gmail_message_id in ('zz-old-1', 'zz-old-2')) and (select count(*) = 1 from public.airbnb_guest_messages where gmail_message_id = 'zz-new-1'), 'retention: Airbnb messages older than 180 days are gone; one at 179 days stays');
select ok((select count(*) = 0 from public.cassy_draft_log where at < now() - interval '180 days') and (select count(*) >= 1 from public.cassy_draft_log where at > now() - interval '180 days'), 'retention: draft-log rows older than 180 days are gone, newer ones stay');

select * from finish();
rollback;
