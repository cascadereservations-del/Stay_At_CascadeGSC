-- Release message_controls_20261225 (Staff 3.4.70 guest-message controls, contract 1.5): the one schedule, the parity with the 20261222 rule, the eight app RPCs and every refusal.
-- Synthetic, invented data only (public repo). Fixtures and writes run as the owner role; only the RPC / privilege checks run as anon / authenticated.
-- Everything rolls back. T = today in Manila; at(n, 'hh:mi') = Manila wall time on T + n.
--   staff  01 owner (P1 row)  02 admin (P1)  03 cleaner (P1)  04 admin (P1 and P2: no single property)  05 inspector (P1)  06 admin (P2 only)  07 signed in, no profile
--   P1 fixtures (confirmed direct unless noted):
--     b1 id on file, check-in T+4, out T+6, confirmed 10 days ago, a failed 'pre_arrival' log row ('started')
--     b2 short notice: confirmed 30 h before its 14:00 check-in T+3 (out T+4), confirmation sent: no pre_arrival
--     b3 + b4 one guest, back to back: b3 T+1..T+3, b4 T+3..T+5 (b4 has_prev, b3 has_next)
--     b5 cancelled   b6 stay over (T-4..T-2)   b7 in the house (T-1..T+1)
--     b8 recorded offline: confirmation skipped card_only 'recorded offline...', check-in T+8, out T+10
--     b9 confirmed a day ago, T+9..T+11   ba id on file, T+9..T+10   bb no ID, T+2..T+3   bc T+10..T+11 with a sent 'checkout_reminder' row
--   P2: bd T+5..T+7 (another property: the parity set covers it, the P1 admin may not touch it)
--   round 2 (audit r1): a1 + a2 one guest back to back (T+2..T+4, T+4..T+6) with a NULL submitted_at (the chain cannot be proven: a2 behaves as before); ba also has a 'door_code' log row 'card offered';
--   b9 has a held 'after_departure' row (host handling); a3 (inserted and removed inside section D) has updated_at = now() for the known past-hour difference; d8 is a template deleted inside section D.
--   Reads of the four tables run through pg_temp.rd / pg_temp.st (security definer, owner rights): authenticated has no SELECT on them, so a direct read after pg_temp.as_user would abort the file (S1).
begin;
select plan(153);

grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;
grant execute on function public.current_staff_authorized(text, uuid) to authenticated, service_role;

create function pg_temp.as_user(p_uid uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated', 'aal', 'aal1', 'iat', extract(epoch from now())::bigint + 60)::text, true),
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
create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('e2251200-0000-4000-8000-0000000000' || p)::uuid $$;
grant execute on function pg_temp.id(text) to public;
create function pg_temp.today() returns date language sql stable as $$ select (now() at time zone 'Asia/Manila')::date $$;
grant execute on function pg_temp.today() to public;
create function pg_temp.at(n int, hm text) returns timestamptz language sql stable as $$ select ((pg_temp.today() + n) + hm::time) at time zone 'Asia/Manila' $$;
grant execute on function pg_temp.at(int, text) to public;
create function pg_temp.t0() returns timestamptz language sql stable as $$ select date_trunc('hour', now()) + interval '1 hour' $$;
create function pg_temp.v1(bid uuid, k text, t timestamptz) returns boolean language sql as
$$ select exists (select 1 from public.due_guest_messages_v1(t) d where d.booking_id = bid and d.message_key = k) $$;
create function pg_temp.v2mode(bid uuid, k text, t timestamptz) returns text language sql as
$$ select (select d.mode from public.due_guest_messages_v2(t) d where d.booking_id = bid and d.message_key = k) $$;
-- owner-rights helpers: rd = one text value from a read, run = one statement, st = state/can_mark_sent/reason of one message of a property-one booking at an explicit p_now (message_states_v1 has no grant)
create function pg_temp.rd(p text) returns text language plpgsql security definer as $f$
declare r text;
begin
  execute p into r;
  return r;
end $f$;
grant execute on function pg_temp.rd(text) to public;
create function pg_temp.run(p text) returns void language plpgsql security definer as $f$
begin
  execute p;
end $f$;
grant execute on function pg_temp.run(text) to public;
create function pg_temp.st(bid uuid, k text, t timestamptz) returns text language sql security definer as $f$
  select x.state || '/' || x.can_mark_sent::text || '/' || coalesce(x.reason, '')
    from public.message_states_v1(t, t - interval '40 days', t + interval '40 days', 'e2251200-0000-4000-8000-0000000000f1'::uuid, bid) x where x.message_key = k
$f$;
grant execute on function pg_temp.st(uuid, text, timestamptz) to public;
-- the 20261222 due rule, copied verbatim as a test-only reference (migration 20261222000000_midstay_no_auto.sql lines 31-102)
create function pg_temp.ref_due_v1(p_now timestamptz) returns table(booking_id uuid, message_key text) language sql stable as $ref$
  with t as (select (p_now at time zone 'Asia/Manila')::date as d),
  b as (
    select bi.id, bi.checkin_date, bi.checkout_date, bi.updated_at, bi.guest_id,
           bi.checkout_date - bi.checkin_date as nights,
           exists (select 1 from public.booking_inquiries n
                    where n.id <> bi.id and bi.guest_id is not null and n.guest_id = bi.guest_id
                      and n.property_id = bi.property_id and n.status = 'confirmed' and n.source = 'direct'
                      and n.checkin_date = bi.checkout_date) as has_next,
           exists (select 1 from public.booking_inquiries p
                    where p.id <> bi.id and bi.guest_id is not null and p.guest_id = bi.guest_id
                      and p.property_id = bi.property_id and p.status = 'confirmed' and p.source = 'direct'
                      and p.checkout_date = bi.checkin_date and p.submitted_at < bi.submitted_at) as has_prev
      from public.booking_inquiries bi, t
     where bi.status = 'confirmed'
       and bi.source = 'direct'
       and bi.checkout_date >= t.d
  ), due as (
    select b.id, 'confirmation'::text as k
      from b, t
     where b.updated_at > p_now - interval '48 hours'
       and b.checkout_date > t.d
       and not b.has_prev
    union all
    select b.id, 'pre_arrival'::text
      from b
     where p_now >= ((b.checkin_date - 2) + time '15:00') at time zone 'Asia/Manila'
       and p_now <  ((b.checkin_date - 2) + time '21:00') at time zone 'Asia/Manila'
       and not b.has_prev
       and not exists (
         select 1 from public.guest_message_log c
          where c.booking_id = b.id and c.message_key = 'confirmation'
            and c.created_at > ((b.checkin_date + time '14:00') at time zone 'Asia/Manila') - interval '48 hours')
    union all
    select b.id, 'checkout_reminder'::text
      from b
     where p_now >= (b.checkout_date + time '09:00') at time zone 'Asia/Manila'
       and p_now <  (b.checkout_date + time '12:00') at time zone 'Asia/Manila'
       and not b.has_next
    union all
    select b.id, 'after_departure'::text
      from b
     where p_now >= (b.checkout_date + time '16:00') at time zone 'Asia/Manila'
       and p_now <  (b.checkout_date + time '22:00') at time zone 'Asia/Manila'
       and not b.has_next
    union all
    select b.id, 'door_code_offer'::text
      from b
      join public.guest_profile_details g on g.guest_id = b.guest_id, t
     where g.id_on_file
       and b.checkin_date between t.d and t.d + 7
  )
  select d.id, d.k
    from due d
   where not exists (
     select 1 from public.guest_message_log l
      where l.booking_id = d.id
        and l.message_key = case d.k when 'door_code_offer' then 'door_code' else d.k end);
$ref$;
create function pg_temp.sweep_ref() returns table(t timestamptz, booking_id uuid, message_key text) language sql stable as
$$ select g.t, r.booking_id, r.message_key from generate_series(pg_temp.t0(), pg_temp.t0() + interval '12 days', interval '1 hour') g(t), lateral pg_temp.ref_due_v1(g.t) r $$;
create function pg_temp.sweep_new() returns table(t timestamptz, booking_id uuid, message_key text) language sql stable as
$$ select g.t, r.booking_id, r.message_key from generate_series(pg_temp.t0(), pg_temp.t0() + interval '12 days', interval '1 hour') g(t), lateral public.due_guest_messages_v1(g.t) r $$;

-- =============================================================================================================================================
-- Fixtures
-- =============================================================================================================================================
insert into auth.users(id) values (pg_temp.id('01')), (pg_temp.id('02')), (pg_temp.id('03')), (pg_temp.id('04')), (pg_temp.id('05')), (pg_temp.id('06')), (pg_temp.id('07'));
insert into public.properties(id, name, is_active) values (pg_temp.id('f1'), 'Zz Controls One', true), (pg_temp.id('f2'), 'Zz Controls Two', true);
insert into public.staff_access_profiles(user_id, role, disabled_at) values
  (pg_temp.id('01'), 'owner', null), (pg_temp.id('02'), 'admin', null), (pg_temp.id('03'), 'cleaner', null), (pg_temp.id('04'), 'admin', null),
  (pg_temp.id('05'), 'inspector', null), (pg_temp.id('06'), 'admin', null);
insert into public.staff_property_access(user_id, property_id) values
  (pg_temp.id('01'), pg_temp.id('f1')), (pg_temp.id('02'), pg_temp.id('f1')), (pg_temp.id('03'), pg_temp.id('f1')), (pg_temp.id('04'), pg_temp.id('f1')),
  (pg_temp.id('04'), pg_temp.id('f2')), (pg_temp.id('05'), pg_temp.id('f1')), (pg_temp.id('06'), pg_temp.id('f2'));
insert into public.guests(id, property_id, name) values
  (pg_temp.id('c1'), pg_temp.id('f1'), 'Zz Guest One'), (pg_temp.id('c2'), pg_temp.id('f1'), 'Zz Guest Two'),
  (pg_temp.id('c3'), pg_temp.id('f1'), 'Zz Guest Three'), (pg_temp.id('c4'), pg_temp.id('f1'), 'Zz Guest Four'), (pg_temp.id('c5'), pg_temp.id('f1'), 'Zz Guest Five');
insert into public.guest_profile_details(guest_id, property_id, id_on_file) values
  (pg_temp.id('c1'), pg_temp.id('f1'), true), (pg_temp.id('c2'), pg_temp.id('f1'), false),
  (pg_temp.id('c3'), pg_temp.id('f1'), false), (pg_temp.id('c4'), pg_temp.id('f1'), true);
alter table public.booking_inquiries alter column submitted_at drop not null;  -- inside the test transaction: a chain with no submitted_at must be insertable
insert into public.booking_inquiries(id, property_id, guest_id, guest_name, guest_email, checkin_date, checkout_date, status, source, submitted_at, updated_at) values
  (pg_temp.id('b1'), pg_temp.id('f1'), pg_temp.id('c1'), 'Zz Booking One',   'b1@example.com', pg_temp.today() + 4,  pg_temp.today() + 6,  'confirmed', 'direct', now() - interval '10 days', now() - interval '10 days'),
  (pg_temp.id('b2'), pg_temp.id('f1'), null,             'Zz Booking Two',   null,             pg_temp.today() + 3,  pg_temp.today() + 4,  'confirmed', 'direct', pg_temp.at(3, '14:00') - interval '30 hours', pg_temp.at(3, '14:00') - interval '30 hours'),
  (pg_temp.id('b3'), pg_temp.id('f1'), pg_temp.id('c3'), 'Zz Booking Three', 'b3@example.com', pg_temp.today() + 1,  pg_temp.today() + 3,  'confirmed', 'direct', now() - interval '5 days',  now() - interval '5 days'),
  (pg_temp.id('b4'), pg_temp.id('f1'), pg_temp.id('c3'), 'Zz Booking Four',  'b4@example.com', pg_temp.today() + 3,  pg_temp.today() + 5,  'confirmed', 'direct', now() - interval '2 days',  now() - interval '2 days'),
  (pg_temp.id('b5'), pg_temp.id('f1'), null,             'Zz Booking Five',  'b5@example.com', pg_temp.today() + 5,  pg_temp.today() + 7,  'cancelled', 'direct', now() - interval '10 days', now() - interval '10 days'),
  (pg_temp.id('b6'), pg_temp.id('f1'), null,             'Zz Booking Six',   'b6@example.com', pg_temp.today() - 4,  pg_temp.today() - 2,  'confirmed', 'direct', now() - interval '20 days', now() - interval '20 days'),
  (pg_temp.id('b7'), pg_temp.id('f1'), null,             'Zz Booking Seven', 'b7@example.com', pg_temp.today() - 1,  pg_temp.today() + 1,  'confirmed', 'direct', now() - interval '3 days',  now() - interval '3 days'),
  (pg_temp.id('b8'), pg_temp.id('f1'), null,             'Zz Booking Eight', 'b8@example.com', pg_temp.today() + 8,  pg_temp.today() + 10, 'confirmed', 'direct', now() - interval '1 hour',  now() - interval '1 hour'),
  (pg_temp.id('b9'), pg_temp.id('f1'), null,             'Zz Booking Nine',  'b9@example.com', pg_temp.today() + 9,  pg_temp.today() + 11, 'confirmed', 'direct', now() - interval '1 day',   now() - interval '1 day'),
  (pg_temp.id('ba'), pg_temp.id('f1'), pg_temp.id('c4'), 'Zz Booking Ten',   null,             pg_temp.today() + 9,  pg_temp.today() + 10, 'confirmed', 'direct', now() - interval '10 days', now() - interval '10 days'),
  (pg_temp.id('bb'), pg_temp.id('f1'), pg_temp.id('c2'), 'Zz Booking Eleven', 'bb@example.com', pg_temp.today() + 2, pg_temp.today() + 3,  'confirmed', 'direct', now() - interval '10 days', now() - interval '10 days'),
  (pg_temp.id('bc'), pg_temp.id('f1'), null,             'Zz Booking Twelve', 'bc@example.com', pg_temp.today() + 10, pg_temp.today() + 11, 'confirmed', 'direct', now() - interval '10 days', now() - interval '10 days'),
  (pg_temp.id('bd'), pg_temp.id('f2'), null,             'Zz Booking Other', 'bd@example.com', pg_temp.today() + 5,  pg_temp.today() + 7,  'confirmed', 'direct', now() - interval '10 days', now() - interval '10 days'),
  (pg_temp.id('a1'), pg_temp.id('f1'), pg_temp.id('c5'), 'Zz Chain A',       'a1@example.com', pg_temp.today() + 2,  pg_temp.today() + 4,  'confirmed', 'direct', null, now() - interval '10 days'),
  (pg_temp.id('a2'), pg_temp.id('f1'), pg_temp.id('c5'), 'Zz Chain B',       'a2@example.com', pg_temp.today() + 4,  pg_temp.today() + 6,  'confirmed', 'direct', null, now() - interval '10 days');
insert into public.guest_message_log(booking_id, message_key, channel, status, detail, created_at) values
  (pg_temp.id('b1'), 'pre_arrival',       'messenger', 'failed',  'started', now()),
  (pg_temp.id('b2'), 'confirmation',      'email',     'sent',    null, pg_temp.at(3, '14:00') - interval '30 hours'),
  (pg_temp.id('b8'), 'confirmation',      'card_only', 'skipped', 'recorded offline: host confirmed in the chat', now()),
  (pg_temp.id('bc'), 'checkout_reminder', 'email',     'sent',    null, now()),
  (pg_temp.id('ba'), 'door_code',         'card_only', 'skipped', 'card offered', now());

-- =============================================================================================================================================
-- A. The key check and the tables
-- =============================================================================================================================================
select lives_ok($$insert into public.guest_message_log(booking_id, message_key, channel, status) values ('e2251200-0000-4000-8000-0000000000b9', 'tpl:e2251200-0000-4000-8000-0000000000d4', 'email', 'sent')$$,
  'the key check accepts tpl:<uuid>');
select throws_ok($$insert into public.guest_message_log(booking_id, message_key, channel, status) values ('e2251200-0000-4000-8000-0000000000b9', 'tpl:x', 'email', 'sent')$$, '23514', null,
  'the key check rejects tpl:x');
select throws_ok($$insert into public.guest_message_log(booking_id, message_key, channel, status) values ('e2251200-0000-4000-8000-0000000000b9', 'TPL:e2251200-0000-4000-8000-0000000000d4', 'email', 'sent')$$, '23514', null,
  'the key check is case-exact: TPL: is rejected');
select lives_ok($$insert into public.guest_message_log(booking_id, message_key, channel, status) values ('e2251200-0000-4000-8000-0000000000b9', 'declined', 'email', 'sent')$$,
  'the built-in list is unchanged: declined is still accepted');
delete from public.guest_message_log where booking_id = pg_temp.id('b9');
insert into public.guest_message_log(booking_id, message_key, channel, status, detail) values (pg_temp.id('b9'), 'after_departure', 'card_only', 'skipped', 'host handling');
select throws_ok($$insert into public.message_settings(property_id, message_key, mode, anchor, day_offset, hour, window_hours, text_source) values ('e2251200-0000-4000-8000-0000000000f1', 'tpl:x', 'auto', 'checkout_day', 0, 9, 3, 'template')$$, '23514', null,
  'message_settings carries the same key check');
select ok((select bool_and(c.relrowsecurity) from pg_class c where c.oid = any (array['public.message_settings'::regclass, 'public.message_skips'::regclass, 'public.message_hand_sends'::regclass, 'public.message_pause'::regclass]))
      and not has_table_privilege('anon', 'public.message_settings', 'select') and not has_table_privilege('authenticated', 'public.message_settings', 'select')
      and not has_table_privilege('authenticated', 'public.message_skips', 'insert') and not has_table_privilege('authenticated', 'public.message_hand_sends', 'insert')
      and not has_table_privilege('authenticated', 'public.message_pause', 'update')
      and has_table_privilege('service_role', 'public.message_settings', 'insert') and has_table_privilege('service_role', 'public.message_pause', 'update'),
  'the four tables are RLS on and service_role only');
select ok(has_function_privilege('service_role', 'public.guest_message_schedule_v1(timestamptz,timestamptz,timestamptz)', 'execute')
      and has_function_privilege('service_role', 'public.due_guest_messages_v2(timestamptz)', 'execute')
      and has_function_privilege('service_role', 'public.due_guest_messages_v1(timestamptz)', 'execute')
      and not has_function_privilege('anon', 'public.guest_message_schedule_v1(timestamptz,timestamptz,timestamptz)', 'execute')
      and not has_function_privilege('authenticated', 'public.guest_message_schedule_v1(timestamptz,timestamptz,timestamptz)', 'execute')
      and not has_function_privilege('authenticated', 'public.due_guest_messages_v2(timestamptz)', 'execute')
      and not has_function_privilege('authenticated', 'public.due_guest_messages_v1(timestamptz)', 'execute'),
  'the schedule and both due functions are service_role only');
select ok((select bool_and(has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('anon', f, 'execute') and not has_function_privilege('service_role', f, 'execute'))
             from unnest(array['public.guest_timeline_v1(uuid)', 'public.messages_upcoming_v1(integer)', 'public.message_settings_list_v1()',
                               'public.message_setting_save_v1(text,text,text,integer,integer,text,integer)', 'public.message_skip_v1(uuid,text)',
                               'public.message_unskip_v1(uuid,text)', 'public.messages_pause_v1(boolean)', 'public.message_sent_by_hand_v1(uuid,text,text)']) f),
  'the eight app RPCs are authenticated only');
select ok((select bool_and(not has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('anon', f, 'execute') and not has_function_privilege('service_role', f, 'execute'))
             from unnest(array['public.message_setting_defaults_v1()', 'public.message_auto_refusal_v1(uuid,text,uuid,text)', 'public.message_pause_blocks_v1(uuid,timestamptz,text)',
                               'public.message_caller_property_v1()', 'public.message_states_v1(timestamptz,timestamptz,timestamptz,uuid,uuid)']) f),
  'the five internal helpers carry no grant');
select is((select string_agg(d.message_key || '/' || d.mode || '/' || d.anchor || '/' || d.day_offset || '/' || d.hour || '/' || d.window_hours || '/' || d.text_source, '|'
                                order by case d.message_key when 'confirmation' then 1 when 'pre_arrival' then 2 when 'checkout_reminder' then 3 else 4 end)
             from public.message_setting_defaults_v1() d),
  'confirmation/auto/confirmed/0/0/12/builtin|pre_arrival/auto/before_checkin/2/15/6/builtin|checkout_reminder/auto/checkout_day/0/9/3/builtin|after_departure/auto/checkout_day/0/16/6/builtin',
  'the defaults are today''s rules: pre_arrival T-2 15:00 for 6 h, checkout_reminder 09:00 for 3 h, after_departure 16:00 for 6 h');

-- =============================================================================================================================================
-- B. Parity with the 20261222 rule, defaults only (P1 and P2 have no saved rows yet): every hour over 12 days
-- =============================================================================================================================================
select is((select count(*) from (select t, booking_id, message_key from pg_temp.sweep_ref() except select t, booking_id, message_key from pg_temp.sweep_new()) x), 0::bigint,
  'parity (defaults): nothing the old rule returned is missing from the new v1, at any hour over 12 days');
select is((select count(*) from (select t, booking_id, message_key from pg_temp.sweep_new() except select t, booking_id, message_key from pg_temp.sweep_ref()) x), 0::bigint,
  'parity (defaults): nothing extra in the new v1, at any hour over 12 days');
select is((select string_agg(distinct message_key, ',' order by message_key) from pg_temp.sweep_ref()), 'after_departure,checkout_reminder,confirmation,door_code_offer,pre_arrival',
  'the parity fixtures exercise all five keys');
select ok((select count(*) from pg_temp.sweep_ref() where booking_id = pg_temp.id('b1')) > 0 and (select count(*) from pg_temp.sweep_new() where booking_id = pg_temp.id('b1')) > 0,
  'the parity sweep is not empty for the id-on-file booking');
-- hand-computed, on the new v1
select ok(not exists (select 1 from pg_temp.sweep_new() where booking_id = pg_temp.id('b4') and message_key in ('confirmation', 'pre_arrival'))
      and exists (select 1 from pg_temp.sweep_new() where booking_id = pg_temp.id('b3') and message_key = 'pre_arrival'),
  'chain: the second booking (has_prev) gets no confirmation and no pre_arrival, the first does');
select ok(not exists (select 1 from pg_temp.sweep_new() where booking_id = pg_temp.id('b3') and message_key in ('checkout_reminder', 'after_departure'))
      and pg_temp.v1(pg_temp.id('b4'), 'checkout_reminder', pg_temp.at(5, '09:00')) and pg_temp.v1(pg_temp.id('b4'), 'after_departure', pg_temp.at(5, '16:00')),
  'chain: the first booking (has_next) gets no check-out messages, the second does');
select ok(not exists (select 1 from pg_temp.sweep_new() where booking_id = pg_temp.id('b2') and message_key = 'pre_arrival'),
  'short notice: confirmed 30 h before check-in with the confirmation sent: no pre_arrival');
select ok(not exists (select 1 from pg_temp.sweep_new() where booking_id in (pg_temp.id('b5'), pg_temp.id('b6'))),
  'a cancelled booking and a stay that is over are due nothing');
select ok(not pg_temp.v1(pg_temp.id('b8'), 'confirmation', pg_temp.t0()) and pg_temp.v1(pg_temp.id('b8'), 'pre_arrival', pg_temp.at(6, '15:00'))
      and pg_temp.v1(pg_temp.id('b8'), 'pre_arrival', pg_temp.at(6, '20:59')) and not pg_temp.v1(pg_temp.id('b8'), 'pre_arrival', pg_temp.at(6, '21:00')),
  'offline-recorded booking: the skipped confirmation row is the lock; pre_arrival still goes 15:00 to 20:59 on check-in - 2');
select ok(pg_temp.v1(pg_temp.id('b1'), 'door_code_offer', pg_temp.at(-3, '00:00')) and not pg_temp.v1(pg_temp.id('b1'), 'door_code_offer', pg_temp.at(-4, '23:59'))
      and pg_temp.v1(pg_temp.id('b1'), 'door_code_offer', pg_temp.at(4, '23:59')) and not pg_temp.v1(pg_temp.id('b1'), 'door_code_offer', pg_temp.at(5, '00:00'))
      and not exists (select 1 from pg_temp.sweep_new() where booking_id = pg_temp.id('bb') and message_key = 'door_code_offer'),
  'door code offer: ID on file only, from check-in - 7 at 00:00 through check-in day (Manila)');
select ok(not pg_temp.v1(pg_temp.id('b1'), 'pre_arrival', pg_temp.at(2, '16:00')) and not pg_temp.v1(pg_temp.id('bc'), 'checkout_reminder', pg_temp.at(11, '10:00'))
      and pg_temp.v1(pg_temp.id('b1'), 'checkout_reminder', pg_temp.at(6, '09:00')) and not pg_temp.v1(pg_temp.id('b1'), 'checkout_reminder', pg_temp.at(6, '12:00')),
  'a logged key is never due again (failed or sent), and the window ends at 12:00');
-- S16: the door code offer already logged as 'card offered' is never due again; a chain with a null submitted_at cannot be proven, so the second booking behaves as before
select ok(not exists (select 1 from pg_temp.sweep_new() where booking_id = pg_temp.id('ba') and message_key = 'door_code_offer')
      and not exists (select 1 from pg_temp.sweep_ref() where booking_id = pg_temp.id('ba') and message_key = 'door_code_offer')
      and pg_temp.rd(format('select count(*)::text from public.guest_message_log where booking_id = %L and message_key = ''door_code''', pg_temp.id('ba'))) = '1',
  'S16 door code: a door_code log row (card offered) keeps the offer from ever being due, in the old rule and the new');
select ok(pg_temp.v1(pg_temp.id('a2'), 'pre_arrival', pg_temp.at(2, '15:00')) and pg_temp.v1(pg_temp.id('a1'), 'pre_arrival', pg_temp.at(0, '16:00'))
      and not exists (select 1 from pg_temp.sweep_new() where booking_id = pg_temp.id('a1') and message_key in ('checkout_reminder', 'after_departure'))
      and pg_temp.v1(pg_temp.id('a2'), 'checkout_reminder', pg_temp.at(6, '09:00')),
  'S16 chain with a null submitted_at: has_next holds for the first (no check-out messages), has_prev cannot be proven for the second (it still gets pre_arrival at check-in - 2, 15:00)');

-- =============================================================================================================================================
-- C. Settings list with no saved rows (defaults, version 0), then the seed
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('02'));
select is((select string_agg(x ->> 'key' || ':' || (x ->> 'version'), ',') from jsonb_array_elements(pg_temp.try('select public.message_settings_list_v1()') -> 'settings') x),
  'confirmation:0,pre_arrival:0,checkout_reminder:0,after_departure:0,mid_stay:0', 'the list shows the four defaults and the by-hand-only mid_stay row at version 0 when nothing is saved');
select ok((pg_temp.try('select public.message_settings_list_v1()') ->> 'paused') = 'false'
      and (select bool_and((x ->> 'auto_allowed')::boolean and (x -> 'auto_why_not') = 'null'::jsonb) from jsonb_array_elements(pg_temp.try('select public.message_settings_list_v1()') -> 'settings') x
            where x ->> 'key' <> 'mid_stay'),
  'not paused, and automatic is allowed for every scheduled built-in row with no reason');
select is((select x ->> 'mode' || '/' || (x ->> 'auto_allowed') || '/' || (x ->> 'auto_why_not') || '/' || (x ->> 'by_hand_only') || '/' || (x ->> 'title')
             from jsonb_array_elements(pg_temp.try('select public.message_settings_list_v1()') -> 'settings') x where x ->> 'key' = 'mid_stay'),
  'by_hand/false/mid_stay/true/Mid-stay check', 'S19 the list names mid_stay as a by-hand-only row: automatic is never allowed (D-451)');
reset role;
-- the migration's seed, replayed for the fixture property
insert into public.message_settings (property_id, message_key, mode, anchor, day_offset, hour, window_hours, text_source, template_id, version, updated_by, updated_at)
select p.id, d.message_key, d.mode, d.anchor, d.day_offset, d.hour, d.window_hours, d.text_source, null, 1, null, 'epoch'::timestamptz
  from public.properties p cross join public.message_setting_defaults_v1() d where p.id in (pg_temp.id('f1'), pg_temp.id('f2'));
select is((select count(*) from public.message_settings where property_id in (pg_temp.id('f1'), pg_temp.id('f2'))), 8::bigint, 'the seed: four rows per property');
select is((select count(*) from pg_temp.sweep_ref() r where not exists (select 1 from pg_temp.sweep_new() n where n.t = r.t and n.booking_id = r.booking_id and n.message_key = r.message_key)), 0::bigint,
  'parity (seeded rows): nothing the old rule returned is missing, at any hour over 12 days');
select is((select count(*) from pg_temp.sweep_new() n where not exists (select 1 from pg_temp.sweep_ref() r where n.t = r.t and n.booking_id = r.booking_id and n.message_key = r.message_key)), 0::bigint,
  'parity (seeded rows): nothing extra, at any hour over 12 days');

-- =============================================================================================================================================
-- D. The schedule and v2: skips, hand sends, back-sends, pause, templates
-- =============================================================================================================================================
-- S13, known and accepted: for a p_now BEFORE a booking's updated_at the 20261222 rule still returns the confirmation (updated_at > p_now - 48 h), the new rule does not (due_at = updated_at).
-- At and after updated_at both agree. a3 is not in the parity sweeps above (inserted here, removed below).
insert into public.booking_inquiries(id, property_id, guest_id, guest_name, guest_email, checkin_date, checkout_date, status, source, submitted_at, updated_at) values
  (pg_temp.id('a3'), pg_temp.id('f1'), null, 'Zz Edited Booking', 'a3@example.com', pg_temp.today() + 3, pg_temp.today() + 5, 'confirmed', 'direct', now(), now());
select ok(exists (select 1 from pg_temp.ref_due_v1(now() - interval '1 hour') r where r.booking_id = pg_temp.id('a3') and r.message_key = 'confirmation')
      and not pg_temp.v1(pg_temp.id('a3'), 'confirmation', now() - interval '1 hour'),
  'S13 known difference: one hour BEFORE the booking''s updated_at the old rule returns the confirmation and the new v1 does not');
select ok(exists (select 1 from pg_temp.ref_due_v1(now() + interval '1 hour') r where r.booking_id = pg_temp.id('a3') and r.message_key = 'confirmation')
      and pg_temp.v1(pg_temp.id('a3'), 'confirmation', now() + interval '1 hour')
      and not pg_temp.v1(pg_temp.id('a3'), 'confirmation', now() + interval '49 hours'),
  'S13: one hour after updated_at both agree (due), and the new window ends 48 h after updated_at');
delete from public.booking_inquiries where id = pg_temp.id('a3');
select is(pg_temp.v2mode(pg_temp.id('b1'), 'checkout_reminder', pg_temp.at(6, '10:00')), 'auto', 'v2 returns the seeded rule as automatic');
insert into public.message_skips(booking_id, message_key) values (pg_temp.id('b1'), 'checkout_reminder');
select ok(not pg_temp.v1(pg_temp.id('b1'), 'checkout_reminder', pg_temp.at(6, '10:00')) and pg_temp.v2mode(pg_temp.id('b1'), 'checkout_reminder', pg_temp.at(6, '10:00')) is null,
  'a staff skip removes the message from v1 and v2');
delete from public.message_skips where booking_id = pg_temp.id('b1');
insert into public.message_hand_sends(booking_id, message_key, note) values (pg_temp.id('b1'), 'checkout_reminder', 'sent');
select ok(not pg_temp.v1(pg_temp.id('b1'), 'checkout_reminder', pg_temp.at(6, '10:00')), 'a hand-sent message is not returned');
delete from public.message_hand_sends where booking_id = pg_temp.id('b1');
-- turning on or moving a time never back-sends: b1 pre_arrival is due at(2,'15:00'), but b1 already has a failed log row, so use bb (check-in T+2, no chain): due at(0,'15:00') .. (0,'21:00')
update public.message_settings set updated_at = pg_temp.at(0, '16:00') where property_id = pg_temp.id('f1') and message_key = 'pre_arrival';
select ok(not pg_temp.v1(pg_temp.id('bb'), 'pre_arrival', pg_temp.at(0, '17:00')),
  'back-send: a rule saved at 16:00 does not send a message that was due at 15:00');
select is(pg_temp.st(pg_temp.id('bb'), 'pre_arrival', pg_temp.at(0, '17:00')), 'not_sent_window_passed/true/Changed after its time: not sent',
  'S6 states: the same row is not_sent_window_passed with its reason, and can be marked sent by hand (v2 never returns it)');
update public.message_settings set updated_at = pg_temp.at(0, '14:00') where property_id = pg_temp.id('f1') and message_key = 'pre_arrival';
select ok(pg_temp.v1(pg_temp.id('bb'), 'pre_arrival', pg_temp.at(0, '17:00')), 'back-send: a rule saved at 14:00 still sends the 15:00 message');
select is(pg_temp.st(pg_temp.id('bb'), 'pre_arrival', pg_temp.at(0, '17:00')), 'next/false/',
  'S6 states: and then the row is next, the sender owns it, no hand send');
update public.message_settings set updated_at = 'epoch'::timestamptz where property_id = pg_temp.id('f1') and message_key = 'pre_arrival';
-- pause: paused now stops automatic rows, remind cards still go
update public.message_settings set mode = 'remind', version = 2, updated_at = 'epoch'::timestamptz where property_id = pg_temp.id('f1') and message_key = 'pre_arrival';
insert into public.message_pause(property_id, paused_at, resumed_at) values (pg_temp.id('f1'), pg_temp.at(0, '00:00'), null);
select ok(not pg_temp.v1(pg_temp.id('b1'), 'checkout_reminder', pg_temp.at(6, '10:00')) and pg_temp.v2mode(pg_temp.id('b1'), 'checkout_reminder', pg_temp.at(6, '10:00')) is null
      and pg_temp.v2mode(pg_temp.id('bb'), 'pre_arrival', pg_temp.at(0, '17:00')) = 'remind',
  'paused now: an automatic row is not returned, a remind card still is');
-- a finished pause: rows due inside it are never back-sent, rows due outside it are
update public.message_pause set paused_at = pg_temp.at(6, '08:00'), resumed_at = pg_temp.at(6, '20:00') where property_id = pg_temp.id('f1');
select ok(not pg_temp.v1(pg_temp.id('b1'), 'checkout_reminder', pg_temp.at(6, '10:00')) and not pg_temp.v1(pg_temp.id('b1'), 'after_departure', pg_temp.at(6, '21:00')),
  'resumed: a message due during the pause is not sent after the resume (09:00 and 16:00 on a 08:00 to 20:00 pause)');
select is((select x.state from public.message_states_v1(pg_temp.at(6, '10:00'), pg_temp.at(6, '00:00'), pg_temp.at(7, '00:00'), pg_temp.id('f1'), pg_temp.id('b1')) x where x.message_key = 'checkout_reminder'),
  'skipped_paused', 'the state of a row that fell inside a finished pause is skipped_paused');
select is(pg_temp.st(pg_temp.id('b1'), 'checkout_reminder', pg_temp.at(6, '10:00')), 'skipped_paused/true/Skipped while paused',
  'ruling 13: a skipped_paused row can be marked sent by hand (it only records)');
update public.message_pause set paused_at = pg_temp.at(7, '08:00'), resumed_at = pg_temp.at(7, '20:00') where property_id = pg_temp.id('f1');
select ok(pg_temp.v1(pg_temp.id('b1'), 'checkout_reminder', pg_temp.at(6, '10:00')), 'a pause on another day does not touch it');
delete from public.message_pause where property_id = pg_temp.id('f1');
update public.message_settings set mode = 'auto', version = 1 where property_id = pg_temp.id('f1') and message_key = 'pre_arrival';

-- mid_stay (ruling 2): b1 checks in T+4 and out T+6; markable from T+4 00:00 through T+6 23:59 Manila, by hand only, and only message_states_v1 knows it
select is(pg_temp.st(pg_temp.id('b1'), 'mid_stay', pg_temp.at(3, '23:59')), 'by_hand/false/Not scheduled: you send this one', 'S4 mid_stay: the day before check-in it cannot be marked');
select is(pg_temp.st(pg_temp.id('b1'), 'mid_stay', pg_temp.at(4, '00:00')), 'by_hand/true/Not scheduled: you send this one', 'S4 mid_stay: from 00:00 on check-in day it can be marked');
select is(pg_temp.st(pg_temp.id('b1'), 'mid_stay', pg_temp.at(6, '23:59')), 'by_hand/true/Not scheduled: you send this one', 'S4 mid_stay: through 23:59 on check-out day it can be marked');
select is(pg_temp.st(pg_temp.id('b1'), 'mid_stay', pg_temp.at(7, '00:00')), 'by_hand/false/Not scheduled: you send this one', 'S4 mid_stay: the day after check-out it cannot be marked');
select ok(not exists (select 1 from public.guest_message_schedule_v1(pg_temp.at(4, '12:00'), pg_temp.at(0, '00:00'), pg_temp.at(12, '00:00')) s where s.message_key = 'mid_stay')
      and not exists (select 1 from public.due_guest_messages_v2(pg_temp.at(5, '12:00')) d where d.message_key = 'mid_stay')
      and not exists (select 1 from pg_temp.sweep_new() where message_key = 'mid_stay')
      and position('mid_stay' in (select p.prosrc from pg_proc p where p.oid = 'public.due_guest_messages_v1(timestamptz)'::regprocedure)) = 0,
  'S4 mid_stay is never in the schedule, v2 or v1 (and v1''s body does not name it)');

-- templates: the reply template seed names the production property, whose keys are unique, so free them inside this transaction
update public.reply_templates set airbnb_key = null where airbnb_key in ('guest_review', 'pre_arrival_welcome');
insert into public.reply_templates(id, property_id, title, body_airbnb, body_messenger, stage, lang, airbnb_key) values
  (pg_temp.id('d1'), pg_temp.id('f1'), 'Zz Door pin text',   'Hello {first_name}, your door code is {door_pin}.', null, 'booked', 'en', null),
  (pg_temp.id('d2'), pg_temp.id('f1'), 'Zz Airbnb only',     'Hello {first_name}, see you soon.', '', 'booked', 'en', null),
  (pg_temp.id('d3'), pg_temp.id('f1'), 'Zz Guest review',    'Wonderful guest, welcome back.', null, 'checked_out', 'en', 'guest_review'),
  (pg_temp.id('d4'), pg_temp.id('f1'), 'Zz Plain text',      'Hello {first_name}, see you soon.', null, 'booked', 'en', null),
  (pg_temp.id('d5'), pg_temp.id('f1'), 'Zz By hand text',    'Hello {first_name}, thank you for staying.', null, 'staying', 'en', null),
  (pg_temp.id('d6'), pg_temp.id('f1'), 'Zz Pre-arrival text', 'Hello {first_name}, your stay is close.', null, 'booked', 'en', 'pre_arrival_welcome'),
  (pg_temp.id('d7'), pg_temp.id('f1'), 'Zz Wi-Fi text',      'The Wi-Fi password is {wifi_password}.', 'Wi-Fi: {wifi_password}', 'staying', 'en', null);
insert into public.message_settings(property_id, message_key, mode, anchor, day_offset, hour, window_hours, text_source, template_id, version, updated_at) values
  (pg_temp.id('f1'), 'tpl:' || pg_temp.id('d1'), 'auto', 'before_checkin', 1, 10, 6, 'template', pg_temp.id('d1'), 1, 'epoch'),
  (pg_temp.id('f1'), 'tpl:' || pg_temp.id('d4'), 'auto', 'before_checkin', 1, 10, 6, 'template', pg_temp.id('d4'), 1, 'epoch'),
  (pg_temp.id('f1'), 'tpl:' || pg_temp.id('d2'), 'auto', 'before_checkin', 1, 10, 6, 'template', pg_temp.id('d2'), 1, 'epoch');
select is((select s.mode from public.guest_message_schedule_v1(pg_temp.at(3, '11:00'), pg_temp.at(3, '00:00'), pg_temp.at(4, '00:00')) s
            where s.booking_id = pg_temp.id('b1') and s.message_key = 'tpl:' || pg_temp.id('d1')), 'remind',
  'the schedule downgrades an automatic template that holds {door_pin} to remind');
select is((select s.due_at::text || '/' || s.window_end::text || '/' || s.mode from public.guest_message_schedule_v1(pg_temp.at(3, '11:00'), pg_temp.at(3, '00:00'), pg_temp.at(4, '00:00')) s
            where s.booking_id = pg_temp.id('b1') and s.message_key = 'tpl:' || pg_temp.id('d4')),
  pg_temp.at(3, '10:00')::text || '/' || pg_temp.at(3, '16:00')::text || '/auto', 'a plain template: 1 day before check-in at 10:00 for 6 h, automatic');
select ok((select s.mode from public.guest_message_schedule_v1(pg_temp.at(3, '11:00'), pg_temp.at(3, '00:00'), pg_temp.at(4, '00:00')) s
            where s.booking_id = pg_temp.id('b1') and s.message_key = 'tpl:' || pg_temp.id('d2')) = 'remind'
      and pg_temp.v2mode(pg_temp.id('b1'), 'tpl:' || pg_temp.id('d2'), pg_temp.at(3, '11:00')) = 'remind',
  'S14 ruling 12: an automatic row for a template with no Messenger version is a remind card for a booking that HAS an e-mail address too (b1)');
select ok(pg_temp.v2mode(pg_temp.id('b1'), 'tpl:' || pg_temp.id('d4'), pg_temp.at(3, '11:00')) = 'auto'
      and pg_temp.v2mode(pg_temp.id('b1'), 'tpl:' || pg_temp.id('d1'), pg_temp.at(3, '11:00')) = 'remind'
      and (select d.text_source || '/' || d.template_id::text from public.due_guest_messages_v2(pg_temp.at(3, '11:00')) d
            where d.booking_id = pg_temp.id('b1') and d.message_key = 'tpl:' || pg_temp.id('d4')) = 'template/' || pg_temp.id('d4')::text,
  'v2 returns the template rows with their mode, text source and template id');
select ok(not pg_temp.v1(pg_temp.id('b1'), 'tpl:' || pg_temp.id('d4'), pg_temp.at(3, '11:00')) and not pg_temp.v1(pg_temp.id('b1'), 'tpl:' || pg_temp.id('d1'), pg_temp.at(3, '11:00')),
  'the old sender (v1) never gets a template row: it would send the built-in text');
select ok(not pg_temp.v1(pg_temp.id('b4'), 'tpl:' || pg_temp.id('d4'), pg_temp.at(1, '11:00')) and pg_temp.v2mode(pg_temp.id('b3'), 'tpl:' || pg_temp.id('d4'), pg_temp.at(0, '11:00')) = 'auto'
      and pg_temp.v2mode(pg_temp.id('b4'), 'tpl:' || pg_temp.id('d4'), pg_temp.at(2, '11:00')) is null,
  'a template anchored on check-in keeps the has_prev chain rule: the second back-to-back booking is not messaged');
-- S2 (ruling 7): a built-in message that follows a template is not a row for the old sender either
insert into public.reply_templates(id, property_id, title, body_airbnb, body_messenger, stage, lang, airbnb_key) values
  (pg_temp.id('d8'), pg_temp.id('f1'), 'Zz Soon gone', 'Hello {first_name}, see you soon.', null, 'booked', 'en', null);
update public.message_settings set text_source = 'template', template_id = pg_temp.id('d8') where property_id = pg_temp.id('f1') and message_key = 'pre_arrival';
select ok(pg_temp.v2mode(pg_temp.id('bb'), 'pre_arrival', pg_temp.at(0, '17:00')) = 'auto' and not pg_temp.v1(pg_temp.id('bb'), 'pre_arrival', pg_temp.at(0, '17:00'))
      and (select d.text_source from public.due_guest_messages_v2(pg_temp.at(0, '17:00')) d where d.booking_id = pg_temp.id('bb') and d.message_key = 'pre_arrival') = 'template',
  'S2: v2 returns an automatic built-in row that follows a template (text source template), v1 does not (the old sender would send the built-in text)');
-- S12: the template row is gone (template_id set null by the foreign key): never automatic
delete from public.reply_templates where id = pg_temp.id('d8');
select is((select s.mode || '/' || s.text_source || '/' || coalesce(s.template_id::text, 'none') from public.guest_message_schedule_v1(pg_temp.at(0, '17:00'), pg_temp.at(0, '00:00'), pg_temp.at(1, '00:00')) s
            where s.booking_id = pg_temp.id('bb') and s.message_key = 'pre_arrival'),
  'remind/template/none', 'S12: a built-in message whose template row was deleted is downgraded to remind');
select is(pg_temp.rd(format('select public.message_auto_refusal_v1(%L, ''pre_arrival'', null, ''template'')', pg_temp.id('f1'))), 'template_missing',
  'S12: the refusal helper says template_missing for a template text source with no template');
update public.message_settings set text_source = 'builtin', template_id = null where property_id = pg_temp.id('f1') and message_key = 'pre_arrival';
select ok(pg_temp.v1(pg_temp.id('bb'), 'pre_arrival', pg_temp.at(0, '17:00')), 'S2: back on its built-in text the row is v1 again');
delete from public.message_settings where message_key like 'tpl:%' and property_id = pg_temp.id('f1');

-- =============================================================================================================================================
-- E. App RPCs: the gate
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('03'));
select is((select count(*) from unnest(array[
  format('select public.guest_timeline_v1(%L)', pg_temp.id('b1')), 'select public.messages_upcoming_v1(7)', 'select public.message_settings_list_v1()',
  'select public.message_setting_save_v1(''pre_arrival'', ''auto'', ''before_checkin'', 2, 15, ''builtin'', 1)', format('select public.message_skip_v1(%L, ''checkout_reminder'')', pg_temp.id('b1')),
  format('select public.message_unskip_v1(%L, ''checkout_reminder'')', pg_temp.id('b1')), 'select public.messages_pause_v1(true)',
  format('select public.message_sent_by_hand_v1(%L, ''pre_arrival'', null)', pg_temp.id('b1'))]) q where pg_temp.try(q) ->> 'err' = '42501'), 8::bigint,
  'a cleaner is refused by all eight RPCs (42501)');
select pg_temp.as_user(pg_temp.id('05'));
select is((select count(*) from unnest(array[
  format('select public.guest_timeline_v1(%L)', pg_temp.id('b1')), 'select public.messages_upcoming_v1(7)', 'select public.message_settings_list_v1()',
  'select public.message_setting_save_v1(''pre_arrival'', ''auto'', ''before_checkin'', 2, 15, ''builtin'', 1)', format('select public.message_skip_v1(%L, ''checkout_reminder'')', pg_temp.id('b1')),
  format('select public.message_unskip_v1(%L, ''checkout_reminder'')', pg_temp.id('b1')), 'select public.messages_pause_v1(true)',
  format('select public.message_sent_by_hand_v1(%L, ''pre_arrival'', null)', pg_temp.id('b1'))]) q where pg_temp.try(q) ->> 'err' = '42501'), 8::bigint,
  'limited access (inspector) is refused by all eight RPCs (42501)');
select pg_temp.as_user(pg_temp.id('07'));
select is((select count(*) from unnest(array[
  format('select public.guest_timeline_v1(%L)', pg_temp.id('b1')), 'select public.messages_upcoming_v1(7)', 'select public.message_settings_list_v1()',
  'select public.message_setting_save_v1(''pre_arrival'', ''auto'', ''before_checkin'', 2, 15, ''builtin'', 1)', format('select public.message_skip_v1(%L, ''checkout_reminder'')', pg_temp.id('b1')),
  format('select public.message_unskip_v1(%L, ''checkout_reminder'')', pg_temp.id('b1')), 'select public.messages_pause_v1(true)',
  format('select public.message_sent_by_hand_v1(%L, ''pre_arrival'', null)', pg_temp.id('b1'))]) q where pg_temp.try(q) ->> 'err' = '42501'), 8::bigint,
  'a signed-in user with no staff profile is refused by all eight RPCs (42501)');
select pg_temp.as_anon();
select is((select count(*) from unnest(array[
  format('select public.guest_timeline_v1(%L)', pg_temp.id('b1')), 'select public.messages_upcoming_v1(7)', 'select public.message_settings_list_v1()',
  'select public.message_setting_save_v1(''pre_arrival'', ''auto'', ''before_checkin'', 2, 15, ''builtin'', 1)', format('select public.message_skip_v1(%L, ''checkout_reminder'')', pg_temp.id('b1')),
  format('select public.message_unskip_v1(%L, ''checkout_reminder'')', pg_temp.id('b1')), 'select public.messages_pause_v1(true)',
  format('select public.message_sent_by_hand_v1(%L, ''pre_arrival'', null)', pg_temp.id('b1'))]) q where pg_temp.try(q) ->> 'err' = '42501'), 8::bigint,
  'anon is refused by all eight RPCs (42501)');
select pg_temp.as_user(pg_temp.id('06'));
select is((select count(*) from unnest(array[
  format('select public.guest_timeline_v1(%L)', pg_temp.id('b1')), format('select public.message_skip_v1(%L, ''checkout_reminder'')', pg_temp.id('b1')),
  format('select public.message_unskip_v1(%L, ''checkout_reminder'')', pg_temp.id('b1')), format('select public.message_sent_by_hand_v1(%L, ''pre_arrival'', null)', pg_temp.id('b1'))]) q
  where pg_temp.try(q) ->> 'err' = '42501'), 4::bigint, 'an admin of another property cannot read or touch this property''s bookings (42501)');
select pg_temp.as_user(pg_temp.id('04'));
select is((select count(*) from unnest(array['select public.messages_upcoming_v1(7)', 'select public.message_settings_list_v1()', 'select public.messages_pause_v1(true)',
  'select public.message_setting_save_v1(''pre_arrival'', ''auto'', ''before_checkin'', 2, 15, ''builtin'', 1)']) q where pg_temp.try(q) ->> 'err' = '42501'), 4::bigint,
  'an admin with two properties has no single property: the list, upcoming, save and pause are refused (42501)');
select is(pg_temp.try(format('select public.guest_timeline_v1(%L)', pg_temp.id('b5'))) ->> 'err', null, 'the same admin can still read one booking they have access to');
select is(pg_temp.try(format('select public.guest_timeline_v1(%L)', 'e2251200-0000-4000-8000-0000000000ee')) ->> 'err', '42501', 'an unknown booking id is refused like a forbidden one (42501)');

-- =============================================================================================================================================
-- F. App RPCs as the admin of P1: settings
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('02'));
select is(pg_temp.try('select public.message_setting_save_v1(''pre_arrival'', ''remind'', ''before_checkin'', 2, 15, ''builtin'', 1)') ->> 'outcome', 'saved', 'save: pre_arrival to remind at version 1 is saved');
select is(pg_temp.try('select public.message_setting_save_v1(''pre_arrival'', ''auto'', ''before_checkin'', 2, 15, ''builtin'', 1)') ->> 'err', '40001', 'save: a stale version is a conflict (40001)');
select is(pg_temp.try('select public.message_setting_save_v1(''pre_arrival'', ''remind'', ''before_checkin'', 2, 15, ''builtin'', 2)') ->> 'outcome', 'unchanged', 'save: the same values again change nothing (version stays 2)');
select is(pg_temp.rd('select version::text from public.message_settings where property_id = ''e2251200-0000-4000-8000-0000000000f1'' and message_key = ''pre_arrival'''), '2', 'the saved row is at version 2');
select is(pg_temp.try('select public.message_setting_save_v1(''pre_arrival'', ''auto'', ''before_checkin'', 3, 10, ''builtin'', 2)') ->> 'outcome', 'saved', 'save: a new time (3 days before at 10:00) is saved');
select is(pg_temp.rd('select s.anchor || ''/'' || s.day_offset || ''/'' || s.hour || ''/'' || s.window_hours || ''/'' || s.mode from public.message_settings s where s.property_id = ''e2251200-0000-4000-8000-0000000000f1'' and s.message_key = ''pre_arrival'''),
  'before_checkin/3/10/6/auto', 'the window stays what it was (6 hours): the RPC has no window argument');
select is(pg_temp.try('select public.message_setting_save_v1(''confirmation'', ''remind'', ''checkout_day'', 5, 3, ''template'', 1)') ->> 'outcome', 'saved', 'save: confirmation takes only the mode');
select is(pg_temp.rd('select s.mode || ''/'' || s.anchor || ''/'' || s.day_offset || ''/'' || s.hour || ''/'' || s.text_source from public.message_settings s where s.property_id = ''e2251200-0000-4000-8000-0000000000f1'' and s.message_key = ''confirmation'''),
  'remind/confirmed/0/0/builtin', 'confirmation keeps its timing and text: only the mode changed');
select is(pg_temp.try('select public.message_setting_save_v1(''checkout_reminder'', ''auto'', ''confirmed'', 0, 9, ''builtin'', 1)') ->> 'msg', 'confirmed_anchor_not_allowed',
  'S7 ruling 10: the confirmed anchor is refused for a built-in message other than confirmation (no confirmed_at yet: updated_at moves on every edit)');
select is(pg_temp.try(format('select public.message_setting_save_v1(%L, ''remind'', ''confirmed'', 0, 10, ''template'', 0)', 'tpl:' || pg_temp.id('d2'))) ->> 'msg', 'confirmed_anchor_not_allowed',
  'S7 ruling 10: and for a template message, even as a reminder card');
select is(pg_temp.try('select public.message_setting_save_v1(''checkout_reminder'', ''auto'', ''checkout_day'', 0, 9, ''template'', 1)') ->> 'err', '22023', 'save: a template text source with no template for the message is refused (22023)');
select is(pg_temp.try('select public.message_setting_save_v1(''pre_arrival'', ''auto'', ''before_checkin'', 3, 10, ''template'', 3)') ->> 'outcome', 'saved', 'save: a built-in message can follow its template (the one with the matching Airbnb key)');
select is(pg_temp.rd('select s.template_id::text || ''/'' || s.text_source from public.message_settings s where s.property_id = ''e2251200-0000-4000-8000-0000000000f1'' and s.message_key = ''pre_arrival'''),
  pg_temp.id('d6')::text || '/template', 'its template id is the property''s pre_arrival_welcome template');
-- invalid input
select is((select count(*) from unnest(array[
  'select public.message_setting_save_v1(''pre_arrival'', ''auto'', ''sometime'', 2, 15, ''builtin'', 4)',
  'select public.message_setting_save_v1(''pre_arrival'', ''auto'', ''before_checkin'', 31, 15, ''builtin'', 4)',
  'select public.message_setting_save_v1(''pre_arrival'', ''auto'', ''before_checkin'', 2, 24, ''builtin'', 4)',
  'select public.message_setting_save_v1(''pre_arrival'', ''auto'', ''checkin_day'', 2, 15, ''builtin'', 4)',
  'select public.message_setting_save_v1(''pre_arrival'', ''sometimes'', ''before_checkin'', 2, 15, ''builtin'', 4)',
  'select public.message_setting_save_v1(''pre_arrival'', ''auto'', ''before_checkin'', 2, 15, ''elsewhere'', 4)',
  'select public.message_setting_save_v1(''no_such_key'', ''auto'', ''before_checkin'', 2, 15, ''builtin'', 0)',
  'select public.message_setting_save_v1(''tpl:x'', ''auto'', ''before_checkin'', 2, 15, ''template'', 0)']) q where pg_temp.try(q) ->> 'err' = '22023'), 8::bigint,
  'save: a bad anchor, offset, hour, anchor with an offset, mode, text source or key is refused (22023)');

-- section 3: automatic is refused, each case
select is(pg_temp.try('select public.message_setting_save_v1(''door_code_offer'', ''auto'', ''before_checkin'', 0, 9, ''builtin'', 0)') ->> 'msg', 'auto_not_allowed:door_code_offer', 'never automatic: the door code offer');
select is(pg_temp.try('select public.message_setting_save_v1(''declined'', ''auto'', ''confirmed'', 0, 0, ''builtin'', 0)') ->> 'msg', 'auto_not_allowed:declined', 'never automatic: declined');
select is(pg_temp.try('select public.message_setting_save_v1(''mid_stay'', ''auto'', ''after_checkin'', 3, 9, ''builtin'', 0)') ->> 'msg', 'auto_not_allowed:mid_stay', 'never automatic: mid-stay (D-451)');
select is(pg_temp.try(format('select public.message_setting_save_v1(%L, ''auto'', ''before_checkin'', 1, 10, ''template'', 0)', 'tpl:' || pg_temp.id('d1'))) ->> 'msg', 'auto_not_allowed:secret_placeholder',
  'never automatic: a template with {door_pin}');
select is(pg_temp.try(format('select public.message_setting_save_v1(%L, ''auto'', ''before_checkin'', 1, 10, ''template'', 0)', 'tpl:' || pg_temp.id('d7'))) ->> 'msg', 'auto_not_allowed:secret_placeholder',
  'never automatic: a template with {wifi_password} (even only in the Messenger text)');
select is(pg_temp.try(format('select public.message_setting_save_v1(%L, ''auto'', ''before_checkin'', 1, 10, ''template'', 0)', 'tpl:' || pg_temp.id('d2'))) ->> 'msg', 'auto_not_allowed:no_messenger_version',
  'never automatic: a template with no Messenger version');
select is(pg_temp.try(format('select public.message_setting_save_v1(%L, ''auto'', ''after_checkout'', 1, 10, ''template'', 0)', 'tpl:' || pg_temp.id('d3'))) ->> 'msg', 'auto_not_allowed:guest_review',
  'never automatic: the guest review template (airbnb_key guest_review)');
select is(pg_temp.try(format('select public.message_setting_save_v1(%L, ''remind'', ''after_checkout'', 1, 10, ''template'', 0)', 'tpl:' || pg_temp.id('d3'))) ->> 'outcome', 'saved',
  'but a reminder card for the guest review template is fine');
select is(pg_temp.try(format('select public.message_setting_save_v1(%L, ''auto'', ''before_checkin'', 1, 10, ''template'', 0)', 'tpl:' || pg_temp.id('de'))) ->> 'err', '22023', 'a template key whose template does not exist is refused');
select is(pg_temp.try(format('select public.message_setting_save_v1(%L, ''auto'', ''before_checkin'', 1, 10, ''template'', 0)', 'tpl:' || pg_temp.id('d4'))) ->> 'outcome', 'saved', 'a plain template can be automatic (new row, version 0 expected)');
select is(pg_temp.try(format('select public.message_setting_save_v1(%L, ''auto'', ''before_checkin'', 1, 10, ''template'', 0)', 'tpl:' || pg_temp.id('d5'))) ->> 'outcome', 'saved', 'a second plain template');
select is(pg_temp.try(format('select public.message_setting_save_v1(%L, ''auto'', ''before_checkin'', 1, 11, ''template'', 0)', 'tpl:' || pg_temp.id('d4'))) ->> 'err', '40001', 'a new-row save for a key that already exists is a conflict (40001)');
select is(pg_temp.try('select public.message_setting_save_v1(''mid_stay'', ''by_hand'', ''after_checkin'', 3, 9, ''builtin'', 0)') ->> 'outcome', 'saved', 'mid-stay can be saved as by_hand');
select is((select x ->> 'version' || '/' || (x ->> 'mode') || '/' || (x ->> 'by_hand_only') from jsonb_array_elements(pg_temp.try('select public.message_settings_list_v1()') -> 'settings') x where x ->> 'key' = 'mid_stay'),
  '1/by_hand/true', 'S19 the saved mid_stay setting is listed as a by-hand-only row at version 1');
select is((select x ->> 'auto_why_not' from jsonb_array_elements(pg_temp.try('select public.message_settings_list_v1()') -> 'settings') x where x ->> 'key' = 'tpl:' || pg_temp.id('d3')), 'guest_review',
  'the list says why automatic is not allowed for the guest review template');
select is((select (x ->> 'auto_allowed')::text from jsonb_array_elements(pg_temp.try('select public.message_settings_list_v1()') -> 'settings') x where x ->> 'key' = 'tpl:' || pg_temp.id('d4')), 'true',
  'and that it is allowed for a plain template');

-- =============================================================================================================================================
-- G. App RPCs: timeline, skip, undo, hand send, upcoming, pause
-- =============================================================================================================================================
select is((select x ->> 'state' from jsonb_array_elements(pg_temp.try(format('select public.guest_timeline_v1(%L)', pg_temp.id('b2')))) x where x ->> 'key' = 'confirmation'), 'sent',
  'timeline: a logged sent message is sent');
select is((select x ->> 'state' || '/' || (x ->> 'reason') || '/' || (x ->> 'can_mark_sent') from jsonb_array_elements(pg_temp.try(format('select public.guest_timeline_v1(%L)', pg_temp.id('b8')))) x where x ->> 'key' = 'confirmation'),
  'skipped/Confirmed in the chat when the booking was recorded/false', 'timeline: the offline-recorded confirmation is skipped with its reason and cannot be marked');
select is((select x ->> 'state' || '/' || (x ->> 'reason') || '/' || (x ->> 'can_mark_sent') from jsonb_array_elements(pg_temp.try(format('select public.guest_timeline_v1(%L)', pg_temp.id('b1')))) x where x ->> 'key' = 'pre_arrival'),
  'needs_you/Sending did not finish/true', 'timeline: a failed log row needs you and can be marked by hand');
select is((select x ->> 'state' from jsonb_array_elements(pg_temp.try(format('select public.guest_timeline_v1(%L)', pg_temp.id('b1')))) x where x ->> 'key' = 'checkout_reminder'), 'next',
  'timeline: a future automatic message is next');
select is((select (x ->> 'at')::timestamptz from jsonb_array_elements(pg_temp.try(format('select public.guest_timeline_v1(%L)', pg_temp.id('b1')))) x where x ->> 'key' = 'checkout_reminder'),
  pg_temp.at(6, '09:00'), 'timeline: its time is check-out day 09:00 Manila');
select is((select x ->> 'channel' || '/' || (x ->> 'expected') from jsonb_array_elements(pg_temp.try(format('select public.guest_timeline_v1(%L)', pg_temp.id('b1')))) x where x ->> 'key' = 'checkout_reminder'),
  'email/true', 'timeline: a booking with an e-mail address expects e-mail');
select is((select x ->> 'channel' from jsonb_array_elements(pg_temp.try(format('select public.guest_timeline_v1(%L)', pg_temp.id('b9')))) x where x ->> 'key' = 'checkout_reminder'),
  'email', 'timeline: b9 has an e-mail too');
select is((select x ->> 'channel' from jsonb_array_elements(pg_temp.try(format('select public.guest_timeline_v1(%L)', pg_temp.id('ba')))) x where x ->> 'key' = 'checkout_reminder'),
  'messenger_or_card', 'timeline: a booking with no e-mail address expects Messenger if the chat is open, else a card');
select is((select x ->> 'state' from jsonb_array_elements(pg_temp.try(format('select public.guest_timeline_v1(%L)', pg_temp.id('b6')))) x where x ->> 'key' = 'checkout_reminder'),
  'not_sent_window_passed', 'timeline: a window that closed with no log row is not_sent_window_passed');
select is(pg_temp.try(format('select public.guest_timeline_v1(%L)', pg_temp.id('b5'))), '[]'::jsonb, 'timeline: a cancelled booking has no messages');
select is((select x ->> 'state' || '/' || (x ->> 'reason') || '/' || (x ->> 'can_mark_sent') from jsonb_array_elements(pg_temp.try(format('select public.guest_timeline_v1(%L)', pg_temp.id('ba')))) x where x ->> 'key' = 'door_code_offer'),
  'sent/Offered to Finance/false', 'S5 ruling 8: a door code offer logged card offered is sent, not needs_you, and cannot be marked');
select is((select x ->> 'state' || '/' || (x ->> 'reason') || '/' || (x ->> 'can_mark_sent') from jsonb_array_elements(pg_temp.try(format('select public.guest_timeline_v1(%L)', pg_temp.id('b9')))) x where x ->> 'key' = 'after_departure'),
  'held/You are handling this chat/true', 'S11 ruling 11: a held row (host handling) is listed as held and can be marked sent by hand');
select is((select x ->> 'state' || '/' || (x ->> 'can_mark_sent') from jsonb_array_elements(pg_temp.try(format('select public.guest_timeline_v1(%L)', pg_temp.id('b1')))) x where x ->> 'key' = 'mid_stay'),
  'by_hand/false', 'S4 timeline: mid_stay is a by_hand row; b1 checks in in 4 days, so it cannot be marked yet');

-- skip and undo
select is(pg_temp.try(format('select public.message_skip_v1(%L, ''checkout_reminder'')', pg_temp.id('b1'))) ->> 'outcome', 'skipped', 'skip: a scheduled message is skipped');
select is(pg_temp.try(format('select public.message_skip_v1(%L, ''checkout_reminder'')', pg_temp.id('b1'))) ->> 'outcome', 'already_skipped', 'skip: a second skip changes nothing');
select is((select x ->> 'state' || '/' || (x ->> 'can_undo') || '/' || (x ->> 'reason') from jsonb_array_elements(pg_temp.try(format('select public.guest_timeline_v1(%L)', pg_temp.id('b1')))) x where x ->> 'key' = 'checkout_reminder'),
  'skipped/true/Skipped by staff', 'timeline: a skipped message shows skipped, undo and its reason');
select pg_temp.as_user(pg_temp.id('01'));
select is(pg_temp.try(format('select public.message_unskip_v1(%L, ''checkout_reminder'')', pg_temp.id('b1'))) ->> 'outcome', 'unskipped', 'undo: the owner can undo a skip');
select is(pg_temp.try(format('select public.message_unskip_v1(%L, ''checkout_reminder'')', pg_temp.id('b1'))) ->> 'outcome', 'not_skipped', 'undo: nothing to undo the second time');
select pg_temp.as_user(pg_temp.id('02'));
select is(pg_temp.try(format('select public.message_skip_v1(%L, ''pre_arrival'')', pg_temp.id('b1'))) ->> 'msg', 'already_logged', 'skip: refused once the message has a log row (22023)');
select is(pg_temp.try(format('select public.message_unskip_v1(%L, ''pre_arrival'')', pg_temp.id('b1'))) ->> 'msg', 'already_logged', 'undo: refused once the message has a log row (22023)');
select is(pg_temp.try(format('select public.message_skip_v1(%L, ''confirmation'')', pg_temp.id('b8'))) ->> 'err', '22023', 'skip: the offline-recorded confirmation row is a log row: refused');
select is(pg_temp.try(format('select public.message_skip_v1(%L, ''checkout_reminder'')', pg_temp.id('b6'))) ->> 'msg', 'not_skippable', 'skip: refused when the window already closed (22023)');
select is(pg_temp.try(format('select public.message_skip_v1(%L, ''wifi'')', pg_temp.id('b1'))) ->> 'err', '22023', 'skip: an unknown key is refused (22023)');
select is(pg_temp.try(format('select public.message_skip_v1(%L, ''after_departure'')', pg_temp.id('b3'))) ->> 'msg', 'no_such_message', 'skip: a message the schedule does not have for this booking (has_next chain) is refused (22023)');
select is(pg_temp.try(format('select public.message_skip_v1(%L, ''door_code'')', pg_temp.id('b1'))) ->> 'key', 'door_code_offer', 'skip: the door code offer can be skipped by either name');
select is(pg_temp.rd('select message_key from public.message_skips where booking_id = ''e2251200-0000-4000-8000-0000000000b1'''), 'door_code', 'and the skip is stored under its log key (door_code)');
select is(pg_temp.try(format('select public.message_unskip_v1(%L, ''door_code_offer'')', pg_temp.id('b1'))) ->> 'outcome', 'unskipped', 'and undone by either name');

-- hand send
select is(pg_temp.try(format('select public.message_sent_by_hand_v1(%L, ''checkout_reminder'', null)', pg_temp.id('b1'))) ->> 'msg', 'sender_owns_it',
  'hand send: refused while the sender still owns an automatic message (22023)');
select pg_temp.run(format('insert into public.message_skips(booking_id, message_key) values (%L, ''checkout_reminder'')', pg_temp.id('b1')));
select is(pg_temp.try(format('select public.message_sent_by_hand_v1(%L, ''checkout_reminder'', null)', pg_temp.id('b1'))) ->> 'msg', 'not_allowed',
  'S3: hand send is refused for a row staff skipped (22023)');
select pg_temp.run(format('delete from public.message_skips where booking_id = %L', pg_temp.id('b1')));
select is(pg_temp.try(format('select public.message_sent_by_hand_v1(%L, ''checkout_reminder'', null)', pg_temp.id('b6'))) ->> 'outcome', 'sent_by_hand',
  'S3 ruling 1: hand send is allowed for a window that closed with no log row (it only records)');
select pg_temp.run(format('insert into public.message_pause(property_id, paused_at, resumed_at) values (%L, %L, %L)', pg_temp.id('f1'), pg_temp.at(-2, '15:00'), pg_temp.at(-2, '17:00')));
select is((select x ->> 'state' || '/' || (x ->> 'can_mark_sent') from jsonb_array_elements(pg_temp.try(format('select public.guest_timeline_v1(%L)', pg_temp.id('b6')))) x where x ->> 'key' = 'after_departure'),
  'skipped_paused/true', 'S15 ruling 13: b6 after_departure fell due at 16:00 inside a finished 15:00 to 17:00 pause: skipped_paused, markable');
select is(pg_temp.try(format('select public.message_sent_by_hand_v1(%L, ''after_departure'', null)', pg_temp.id('b6'))) ->> 'outcome', 'sent_by_hand',
  'S15 ruling 13: hand send on a skipped_paused row records instead of raising sender_owns_it');
select pg_temp.run(format('delete from public.message_pause where property_id = %L', pg_temp.id('f1')));
select is(pg_temp.try(format('select public.message_sent_by_hand_v1(%L, ''door_code_offer'', null)', pg_temp.id('ba'))) ->> 'msg', 'already_sent',
  'S5 ruling 8: the offered door code row is not markable again (22023)');
select is(pg_temp.try(format('select public.message_sent_by_hand_v1(%L, ''after_departure'', ''I did it'')', pg_temp.id('b9'))) ->> 'outcome', 'sent_by_hand',
  'S11 ruling 11: a held row can be marked sent by hand');
select is(pg_temp.try(format('select public.message_sent_by_hand_v1(%L, ''pre_arrival'', %L)', pg_temp.id('b1'), repeat('x', 201))) ->> 'err', '22023', 'hand send: a note over 200 characters is refused (22023)');
select is(pg_temp.try(format('select public.message_sent_by_hand_v1(%L, ''pre_arrival'', ''sent by Messenger'')', pg_temp.id('b1'))) ->> 'outcome', 'sent_by_hand', 'hand send: a failed message can be marked');
select is(pg_temp.try(format('select public.message_sent_by_hand_v1(%L, ''pre_arrival'', null)', pg_temp.id('b1'))) ->> 'msg', 'already_sent', 'hand send: marking twice is refused (22023)');
select is((select x ->> 'state' from jsonb_array_elements(pg_temp.try(format('select public.guest_timeline_v1(%L)', pg_temp.id('b1')))) x where x ->> 'key' = 'pre_arrival'), 'sent_by_hand', 'timeline: it now shows sent_by_hand');
select is(pg_temp.rd(format('select count(*)::text from public.guest_message_log where booking_id = %L and message_key = ''pre_arrival'' and status = ''failed'' and detail = ''started''', pg_temp.id('b1'))), '1',
  'a hand send never touches guest_message_log');
select is(pg_temp.try(format('select public.message_sent_by_hand_v1(%L, %L, null)', pg_temp.id('b7'), 'tpl:' || pg_temp.id('d2'))) ->> 'msg', 'no_such_message',
  'S8 hand send: a template key the booking has no saved row for (d2 has none after the cleanup) is refused (no_such_message)');
select is(pg_temp.try(format('select public.message_sent_by_hand_v1(%L, %L, null)', pg_temp.id('b7'), 'tpl:' || pg_temp.id('d3'))) ->> 'msg', 'not_allowed',
  'S8 hand send: the guest review reminder of b7 (checks out T+1, saved after_checkout + 1 day at 10:00 = T+2 10:00) has a row but its time has not come (22023)');
select is(pg_temp.try(format('select public.message_setting_save_v1(%L, ''by_hand'', ''after_checkin'', 0, 0, ''template'', 0)', 'tpl:' || pg_temp.id('d5'))) ->> 'err', '40001', 'the template d5 already has a row: the new-row save conflicts');
select is(pg_temp.try(format('select public.message_setting_save_v1(%L, ''by_hand'', ''after_checkin'', 0, 0, ''template'', 1)', 'tpl:' || pg_temp.id('d5'))) ->> 'outcome', 'saved', 'a by_hand row anchored on check-in day 0 at 00:00');
select is(pg_temp.try(format('select public.message_sent_by_hand_v1(%L, %L, null)', pg_temp.id('b7'), 'tpl:' || pg_temp.id('d5'))) ->> 'outcome', 'sent_by_hand',
  'hand send: a by_hand row whose time has passed (b7 checked in yesterday) can be marked');
select is(pg_temp.try(format('select public.message_sent_by_hand_v1(%L, %L, null)', pg_temp.id('b1'), 'tpl:' || pg_temp.id('d5'))) ->> 'msg', 'not_allowed',
  'hand send: a by_hand row whose time has not come (b1 checks in in 4 days) is refused (22023)');
select is(pg_temp.try(format('select public.message_sent_by_hand_v1(%L, ''mid_stay'', null)', pg_temp.id('b1'))) ->> 'msg', 'not_allowed', 'S4 mid_stay: refused before check-in day (b1, 22023)');
select is(pg_temp.try(format('select public.message_sent_by_hand_v1(%L, ''mid_stay'', null)', pg_temp.id('b6'))) ->> 'msg', 'not_allowed', 'S4 mid_stay: refused after check-out day (b6 left 2 days ago, 22023)');
select is(pg_temp.try(format('select public.message_sent_by_hand_v1(%L, ''mid_stay'', ''asked at the door'')', pg_temp.id('b7'))) ->> 'outcome', 'sent_by_hand', 'S4 mid_stay: allowed while in the house (b7 checked in yesterday, out tomorrow)');

-- upcoming and pause
select is(pg_temp.try('select public.messages_upcoming_v1(0)') ->> 'err', '22023', 'upcoming: 0 days is refused (22023)');
select is(pg_temp.try('select public.messages_upcoming_v1(15)') ->> 'err', '22023', 'upcoming: 15 days is refused (22023)');
select ok((select count(*) from jsonb_array_elements(pg_temp.try('select public.messages_upcoming_v1(7)')) x where x ->> 'key' = 'pre_arrival' and x ->> 'booking_id' = pg_temp.id('bb')::text
             and (x ->> 'at')::timestamptz = pg_temp.at(-1, '10:00')) = 1,
  'S9 upcoming: pre_arrival now runs 3 days before check-in at 10:00 (saved in section F): the booking checking in in 2 days is listed at yesterday 10:00 Manila');
select ok((select bool_and(x ->> 'booking_id' is not null and x ->> 'guest_name' is not null and x ->> 'checkin_date' is not null and (x ->> 'paused') = 'false')
             from jsonb_array_elements(pg_temp.try('select public.messages_upcoming_v1(7)')) x)
      and not exists (select 1 from jsonb_array_elements(pg_temp.try('select public.messages_upcoming_v1(7)')) x where x ->> 'booking_id' = pg_temp.id('bd')::text),
  'upcoming: every row carries booking id, guest name, check-in and paused = false, and no row of another property');
select is(pg_temp.try('select public.messages_pause_v1(true)') ->> 'paused', 'true', 'pause: paused');
select ok((select bool_and((x ->> 'paused') = 'true') from jsonb_array_elements(pg_temp.try('select public.messages_upcoming_v1(7)')) x)
      and (pg_temp.try('select public.message_settings_list_v1()') ->> 'paused') = 'true',
  'pause: every upcoming row and the settings list say paused');
select is((pg_temp.try('select public.messages_pause_v1(true)') ->> 'paused_at')::timestamptz,
  pg_temp.rd('select paused_at::text from public.message_pause where property_id = ''e2251200-0000-4000-8000-0000000000f1'' ')::timestamptz, 'S10 pause: pausing again keeps the first pause time');
select is(pg_temp.try('select public.messages_pause_v1(false)') ->> 'paused', 'false', 'pause: resumed');
select is(pg_temp.try('select public.messages_pause_v1(null)') ->> 'err', '22023', 'pause: null is refused (22023)');

select * from finish();
rollback;
