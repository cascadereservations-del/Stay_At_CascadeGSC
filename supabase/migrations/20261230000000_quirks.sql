-- Quirks release (Lloyd 2026-12-03, D-463; contract docs/quirks-20261203/contracts.md "RPCs", lane L1 SQL). Server side of four Staff app items (A1 amendment: no-reply seen guard, app facts).
--
--   concierge_threads.no_reply_at timestamptz (new, nullable, no default): when staff said "No reply needed" for the thread. Never granted to a client role.
--   s_cf_waiting_v1()          REPLACED (same signature and columns: psid, needs_reply, waiting_since). needs_reply = an open hand-off, OR (the host holds the chat: human_until in the future,
--                              AND the last turn is the guest's, AND that turn is newer than now() - 7 days, AND newer than coalesce(no_reply_at, -infinity)).
--                              A last turn without a readable time counts as newer (fails towards showing, as the live body does today). waiting_since is unchanged.
--                              Readers that follow without being replaced (ML-11): concierge_conversations_v1 (live body already carries needs_reply and waiting_since from this function, so it is NOT
--                              replaced, contract item 3), concierge_waiting_v1 (Manage card), notices_v1 inbox_open (Home count). No other function or Edge Function reads s_cf_waiting_v1.
--   concierge_no_reply_v1(p_psid text, p_seen_at timestamptz default null)      NEW (one function, no overload; A1.1, S2.5). When p_seen_at is given and the thread's last guest turn (the last turn with role guest) has a readable
--                              time newer than p_seen_at (compared to the millisecond), NOTHING changes (no update, no audit row) and the answer is {ok:false, outcome:'newer_message'}: Staff sends the time of the newest guest turn it shows,
--                              so a message that arrived after the screen was loaded is not dismissed unseen (audit L1-2). An unreadable time or a null p_seen_at skips that check. Gate: manage_guest_inbox (active owner/admin),
--                              42501 'staff access denied' otherwise (the staff_guide_usage_v1 gate and error). Sets no_reply_at and closes open concierge_handoffs rows of that psid with status 'dismissed' (allowed by the CHECK; no code path
--                              writes it today, 15 live rows were closed by hand; the reply path writes 'sent', which would be untrue here), resolved_by 'staff app (no reply needed)', resolved_at now(), sent_text left null.
--                              human_until is not touched. Two ways, by p_seen_at (audit K1-5):
--                                p_seen_at null: no_reply_at = now() and every open hand-off of the psid is closed (the contract's first rule).
--                                p_seen_at given: no_reply_at = least(now(), the time of the last guest turn on the thread; now() when unreadable), so a message saved after the click is newer than it and shows; and only hand-offs raised
--                                no later than what is saved on the thread are closed (created_at <= concierge_threads.updated_at + 60 seconds). A hand-off raised for a message that is not saved yet stays open (its row is written while the bot
--                                works, before the thread save, so it is newer than updated_at by more than the slack). Every saver sets updated_at to the webhook start (read 2026-12-03 in messenger-concierge index.ts saveSideTurn, the main
--                                save, the Telegram card row, the Page-inbox echo row and the seed row; host-reply/index.ts; _shared/cascade-core/messenger.ts setFlowStep; record_offline_booking.sql), while the hand-off row takes the database
--                                clock a few seconds later in the same call (index.ts concierge_handoffs insert is before the save): the 60 s slack lets that same-turn hand-off count as saved. The one case it can still close is a guest's second
--                                message raised less than 60 s after the first was saved, if staff press the button in the few seconds before the second is saved: the Telegram card and the chat text remain, and an open hand-off is the only thing hidden then.
--                                A hand-off whose message never got saved (a crash) stays open and shows (fails towards showing).
--                              A hand-off opened after p_seen_at is NOT a trigger for newer_message on its own: it is usually newer than the turn staff is looking at. One admin_audit_log row per call, in the concierge_resume_cassy_v1 pattern
--                              (entity id = md5(psid)::uuid, states carry psid_short only, no guest text). Unknown psid: {ok:false, outcome:'not_found'} (the resume_cassy shape). A repeat call is safe.
--                              Nothing in the database fires on these updates (live 2026-12-03: no trigger on concierge_handoffs or concierge_threads, no cron on either, no realtime publication),
--                              so the call itself sends nothing to a guest or to Telegram. But an open hand-off also holds back the automatic mid-stay message (complaint or safety) and Cassy (24 h safety, 12 h other):
--                              closing it lifts those holds, exactly as a normal staff reply does. The Telegram card keeps its buttons; a later tap answers "Option not found." and a typed reply to it is not sent.
--   staff_verifier_findings_v1()            NEW. {ok, findings:[{key, check_id, severity, title, detail, first_seen, last_seen}]}: status 'open' only (the notices_v1 open rule; verifier_findings has no
--                              property column, so notices_v1 applies no property rule and neither does this), newest last_seen first, key as tie-break, max 200. title goes through staff_redact_v1 like notices_v1.
--                              detail is cut to an allow-list of scalar keys (a string value is cut out when longer than 40 characters): the V24 meter keys before, checkout, days, kind, kwh_per_day, m3_per_day,
--                              meter, prev, reading, reading_id, session_id, source, taken, water_before, water_prev; and the date, count and category keys diff, direction, d, fail_band, from, to, left_pct, limit,
--                              metric, month, n, pct, projected, provider, recomputed, risk, shown, since, status, step, stay_from, stay_to, block_from, block_to, calendar_from, calendar_to, email_from,
--                              email_to, arrives, unit. Never passed: guest, email, psid, uid, code, booking, reservation, event, note, asked, label, title, id, auto and any other key (live key sets read 2026-12-03).
--   staff_site_funnel_v1(p_days int default 30)   NEW. Gate as above. p_days clamped to 1..90; the window is p_days Manila dates, today included. Reads site_funnel_events only, counts only, no session id.
--                              Returns {ok, days, since (first Manila date of the window), first_event_at (earliest event in the table), likely_automatic, page_views, sessions, steps[9, contract order, distinct sessions and
--                              events per step], errors[{code, n}] (top 20), contact{airbnb_outbound, contact_outbound} (events)}. sessions and page_views exclude likely automatic sessions.
--                              Sessions are grouped by the events inside the window (a session whose earlier steps fall before the window is judged only by its events inside it).
--   Likely automatic session (measured on live, read only, 2026-12-03: 11071 sessions since 2026-08-24; 11052 have page_view events only, 19 have a later step; every event carries a viewport_group;
--   the busiest session has 13 page views, so the contract's two clauses alone match 0 sessions): a session with page_view events only AND any of
--     (1) no viewport_group on any event, (2) more than 30 page views, (3) two or more page views all inside 2 seconds (140 sessions),
--     (4) it started in a Manila minute in which 10 or more page_view-only sessions started: automatic waves arrive 30 to 68 sessions a minute (9332 sessions; the 3 busiest days, 24 to 26 Nov, hold 5383 of them),
--         one session with steps sat in such a minute and is kept (it has steps).
--   Together 9380 sessions are likely automatic, 1691 remain (1672 page-view-only, 19 with steps). A session with any step event inside the window is never automatic. The rest is an estimate and leans towards counting too many people: it is an upper limit on people (waves of 5 to 9 starts a minute are not cut), so Staff says "likely" and "at most".
--   staff_app_facts_v1()                    NEW (A1.2). Gate as above. {ok, airbnb_synced_at (max calendar_sync_log.synced_at where source 'airbnb' and status 'ok', this property), booking_created {calendar_events.uid: created_at as
--                              UTC ISO text} for direct, confirmed stays with check-out on or after Manila today and check-in within 60 days, guide {first_event_at (earliest guide_events.received_at; rows go after 30 days),
--                              sign_ins_30d (guide_sessions created in the last 30 days), sign_ins_outside_stay_30d (Manila date of the sign-in before check-in minus 3 days, or after the check-out date, of the stay its guide thread
--                              belongs to; or the thread has no calendar event)}}. Counts only: no id, token, name or guide thread. staff_home_v1 is not replaced.
-- Guard (55000, nothing changes): s_cf_waiting_v1 must be the live body this was cut from (2026-12-03, md5 of prosrc with CR stripped) or this release's own body (a second run); concierge_conversations_v1 must already
-- carry needs_reply. Grants restated (ML-21).
-- Rollback: supabase/rollbacks/20261230_quirks.sql (restores the s_cf_waiting_v1 body, drops the four new functions and the column; hand-offs already closed stay closed).
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction (a failed read-back below rolls everything back).
-- Release order: this SQL first (the column is nullable, the old Staff app keeps working), then Staff 3.4.80 (it fails soft when a function is missing).


-- 1. guard ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
do $$
declare v_md5 text;
begin
  select md5(replace(p.prosrc, E'\r', '')) into v_md5
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 's_cf_waiting_v1' and pg_get_function_identity_arguments(p.oid) = '';
  if v_md5 is null then raise exception 'quirks: public.s_cf_waiting_v1 is missing' using errcode = '55000'; end if;
  if v_md5 not in ('329da92b282f0ba14ff2075b8c2ebc0f', 'e3abff9942d72ebc7c013170d3127751') then raise exception 'quirks: public.s_cf_waiting_v1 is not the body this release was cut from (md5 %)', v_md5 using errcode = '55000'; end if;
  if to_regprocedure('public.concierge_conversations_v1(integer)') is null
     or pg_get_function_result(to_regprocedure('public.concierge_conversations_v1(integer)')) not like '%needs_reply boolean%' then
    raise exception 'quirks: concierge_conversations_v1 does not carry needs_reply (cf_confirm_flow not applied?)' using errcode = '55000'; end if;
  if to_regprocedure('public.current_staff_authorized(text,uuid)') is null or to_regprocedure('public.staff_redact_v1(text)') is null then
    raise exception 'quirks: current_staff_authorized or staff_redact_v1 is missing' using errcode = '55000'; end if;
  if to_regclass('public.calendar_sync_log') is null or to_regclass('public.guide_sessions') is null or to_regclass('public.guide_threads') is null or to_regclass('public.guide_events') is null then
    raise exception 'quirks: calendar_sync_log, guide_sessions, guide_threads or guide_events is missing' using errcode = '55000'; end if;
end $$;

-- 2. column --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
alter table public.concierge_threads add column if not exists no_reply_at timestamptz;
comment on column public.concierge_threads.no_reply_at is 'When staff last said "No reply needed" for this thread (concierge_no_reply_v1). A guest turn newer than this, or a new open hand-off, needs a reply again. Null = never. Service-role table: no client grant.';

-- 3. the waiting rule, written once ---------------------------------------------------------------------------------------------------------------------------------------------------------
create or replace function public.s_cf_waiting_v1()
returns table (psid text, needs_reply boolean, waiting_since timestamptz)
language sql
stable
set search_path to ''
as $fn$
  -- cf_confirm_flow body plus quirks (D-463): the guest's last turn must be newer than 7 days and newer than no_reply_at; an unreadable time counts as newer; an open hand-off needs a reply by itself.
  select t.psid, x.needs_reply,
         case when not x.needs_reply then null
              when oh.n > 0 then oh.oldest
              else coalesce((select max(public.s_cf_ts_v1(e ->> 'at')) from jsonb_array_elements(t.history) e where e ->> 'role' = 'guest'), t.updated_at)
         end
    from public.concierge_threads t
    cross join lateral (select count(*)::int as n, min(h.created_at) as oldest
                          from public.concierge_handoffs h where h.psid = t.psid and h.status = 'open') oh
    cross join lateral (select public.s_cf_ts_v1((t.history -> -1) ->> 'at') as lt) l
    cross join lateral (select coalesce(oh.n > 0
                                        or (t.human_until > now() and (t.history -> -1) ->> 'role' = 'guest'
                                            and (l.lt is null or (l.lt > now() - interval '7 days' and l.lt > coalesce(t.no_reply_at, '-infinity'::timestamptz)))), false) as needs_reply) x
   where jsonb_typeof(t.history) = 'array';
$fn$;
revoke all on function public.s_cf_waiting_v1() from public, anon, authenticated, service_role;   -- internal: live ACL is postgres only; the definer functions call it as their owner

-- 4. "No reply needed" -----------------------------------------------------------------------------------------------------------------------------------------------------------------------
drop function if exists public.concierge_no_reply_v1(text);   -- one function, no overload (A1.1): the one-argument form was never applied, this keeps a re-run clean
create or replace function public.concierge_no_reply_v1(p_psid text, p_seen_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $fn$
declare
  v_prop constant uuid := '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
  v_now  timestamptz := now();
  t public.concierge_threads%rowtype;
  v_n int;
  v_last timestamptz;
  v_set  timestamptz := now();
begin
  if not coalesce(public.current_staff_authorized('manage_guest_inbox', v_prop), false) then
    raise exception using errcode = '42501', message = 'staff access denied'; end if;
  select * into t from public.concierge_threads where psid = p_psid for update;
  if not found then return jsonb_build_object('ok', false, 'outcome', 'not_found'); end if;
  if p_seen_at is not null and jsonb_typeof(t.history) = 'array' then
    -- the time of the last guest turn (by position); unreadable = no check (the contract fails towards the staff action working)
    select public.s_cf_ts_v1(x.e ->> 'at') into v_last
      from jsonb_array_elements(t.history) with ordinality x(e, i) where x.e ->> 'role' = 'guest' order by x.i desc limit 1;
    if v_last is not null and date_trunc('milliseconds', v_last) > date_trunc('milliseconds', p_seen_at) then
      return jsonb_build_object('ok', false, 'outcome', 'newer_message'); end if;
  end if;
  -- seen mode (S2.5): the time on the thread is the last guest turn staff could have seen; only hand-offs raised no later than what is saved are closed
  if p_seen_at is not null and v_last is not null then v_set := least(v_now, v_last); end if;
  update public.concierge_threads set no_reply_at = v_set where psid = t.psid;
  update public.concierge_handoffs set status = 'dismissed', resolved_by = 'staff app (no reply needed)', resolved_at = v_now
   where psid = t.psid and status = 'open' and (p_seen_at is null or created_at <= t.updated_at + interval '60 seconds');
  get diagnostics v_n = row_count;
  insert into public.admin_audit_log(property_id, entity_table, entity_id, action, before_state, after_state, reason, actor_user_id)
  values (v_prop, 'concierge_threads', md5(t.psid)::uuid, 'update',
          jsonb_build_object('psid_short', left(md5(t.psid), 8), 'no_reply_at', t.no_reply_at),
          jsonb_build_object('psid_short', left(md5(t.psid), 8), 'no_reply_at', v_set, 'handoffs_closed', v_n),
          'No reply needed', auth.uid());
  return jsonb_build_object('ok', true, 'psid', t.psid, 'no_reply_at', v_set, 'handoffs_closed', v_n);
end;
$fn$;
revoke all on function public.concierge_no_reply_v1(text, timestamptz) from public, anon, authenticated, service_role;
grant execute on function public.concierge_no_reply_v1(text, timestamptz) to authenticated, service_role;

-- 5. open verifier findings for the Needs action list ------------------------------------------------------------------------------------------------------------------------------------------
create or replace function public.staff_verifier_findings_v1()
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $fn$
declare
  v_prop constant uuid := '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
  v_keys constant text[] := array['before','checkout','days','kind','kwh_per_day','m3_per_day','meter','prev','reading','reading_id','session_id','source','taken','water_before','water_prev',
    'diff','direction','d','fail_band','from','to','left_pct','limit','metric','month','n','pct','projected','provider','recomputed','risk','shown','since','status','step',
    'stay_from','stay_to','block_from','block_to','calendar_from','calendar_to','email_from','email_to','arrives','unit'];
begin
  if not coalesce(public.current_staff_authorized('manage_guest_inbox', v_prop), false) then
    raise exception using errcode = '42501', message = 'staff access denied'; end if;
  return jsonb_build_object('ok', true, 'findings', coalesce((
    select jsonb_agg(jsonb_build_object('key', x.key, 'check_id', x.check_id, 'severity', x.severity, 'title', public.staff_redact_v1(x.title), 'detail', x.detail,
                                        'first_seen', x.first_seen, 'last_seen', x.last_seen) order by x.last_seen desc, x.key)
      from (select f.key, f.check_id, f.severity, f.title, f.first_seen, f.last_seen,
                   case when jsonb_typeof(f.detail) = 'object'
                        then coalesce((select jsonb_object_agg(e.key, e.value) from jsonb_each(f.detail) e
                                        where e.key = any (v_keys) and jsonb_typeof(e.value) in ('string', 'number', 'boolean')
                                          and (jsonb_typeof(e.value) <> 'string' or char_length(e.value #>> '{}') <= 40)), '{}'::jsonb)
                        else '{}'::jsonb end detail
              from public.verifier_findings f
             where f.status = 'open'
             order by f.last_seen desc, f.key
             limit 200) x), '[]'::jsonb));
end;
$fn$;
revoke all on function public.staff_verifier_findings_v1() from public, anon, authenticated, service_role;
grant execute on function public.staff_verifier_findings_v1() to authenticated, service_role;

-- 6. booking site funnel ---------------------------------------------------------------------------------------------------------------------------------------------------------------------
create or replace function public.staff_site_funnel_v1(p_days int default 30)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $fn$
declare
  v_prop  constant uuid := '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
  v_days  int  := greatest(1, least(coalesce(p_days, 30), 90));
  v_first date := (now() at time zone 'Asia/Manila')::date - (greatest(1, least(coalesce(p_days, 30), 90)) - 1);
  v_since timestamptz := ((now() at time zone 'Asia/Manila')::date - (greatest(1, least(coalesce(p_days, 30), 90)) - 1))::timestamp at time zone 'Asia/Manila';
  v_out   jsonb;
begin
  if not coalesce(public.current_staff_authorized('manage_guest_inbox', v_prop), false) then
    raise exception using errcode = '42501', message = 'staff access denied'; end if;
  with ev as (
    select e.session_id, e.event_name, e.occurred_at, e.viewport_group, e.error_code
      from public.site_funnel_events e where e.occurred_at >= v_since),
  ss as (
    select e.session_id, count(*) filter (where e.event_name = 'page_view') pv, count(*) filter (where e.event_name <> 'page_view') o,
           count(e.viewport_group) vg, min(e.occurred_at) t0, max(e.occurred_at) t1
      from ev e group by e.session_id),
  bm as (select date_trunc('minute', s.t0) mn, count(*) c from ss s where s.o = 0 group by 1),
  cl as (   -- likely automatic: page views only AND (no viewport, over 30 views, 2+ views inside 2 s, or started in a minute with 10+ page-view-only sessions); see the header
    select s.session_id, s.pv, (s.o = 0 and (s.vg = 0 or s.pv > 30 or (s.pv >= 2 and s.t1 - s.t0 <= interval '2 seconds') or coalesce(b.c, 0) >= 10)) auto
      from ss s left join bm b on b.mn = date_trunc('minute', s.t0)),
  good as (select e.* from ev e join cl c on c.session_id = e.session_id where not c.auto)
  select jsonb_build_object(
    'ok', true, 'days', v_days, 'since', v_first,
    'first_event_at', (select min(f.occurred_at) from public.site_funnel_events f),
    'likely_automatic', (select count(*) filter (where c.auto) from cl c),
    'page_views', coalesce((select sum(c.pv) filter (where not c.auto) from cl c), 0),
    'sessions', (select count(*) filter (where not c.auto) from cl c),
    'steps', (select jsonb_agg(jsonb_build_object('event', s.name, 'sessions', coalesce(g.sessions, 0), 'events', coalesce(g.events, 0)) order by s.n)
                from unnest(array['page_view', 'hero_check_dates', 'date_range_selected', 'guest_details_started', 'guest_details_valid', 'payment_method_viewed',
                                  'receipt_selected', 'reservation_submit', 'reservation_success']) with ordinality s(name, n)
                left join (select e.event_name, count(distinct e.session_id) sessions, count(*) events from good e group by e.event_name) g on g.event_name = s.name),
    'errors', coalesce((select jsonb_agg(jsonb_build_object('code', q.code, 'n', q.n) order by q.n desc, q.code)
                          from (select e.error_code code, count(*) n from good e where e.error_code is not null group by e.error_code order by count(*) desc, e.error_code limit 20) q), '[]'::jsonb),
    'contact', jsonb_build_object('airbnb_outbound', (select count(*) from good e where e.event_name = 'airbnb_outbound'),
                                  'contact_outbound', (select count(*) from good e where e.event_name = 'contact_outbound')))
    into v_out;
  return v_out;
end;
$fn$;
revoke all on function public.staff_site_funnel_v1(int) from public, anon, authenticated, service_role;
grant execute on function public.staff_site_funnel_v1(int) to authenticated, service_role;

-- 6b. app facts for the Staff gating and the guide card (A1.2) -----------------------------------------------------------------------------------------------------------------------------------
create or replace function public.staff_app_facts_v1()
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $fn$
declare
  v_prop  constant uuid := '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
  v_today date := (now() at time zone 'Asia/Manila')::date;
begin
  if not coalesce(public.current_staff_authorized('manage_guest_inbox', v_prop), false) then
    raise exception using errcode = '42501', message = 'staff access denied'; end if;
  return jsonb_build_object(
    'ok', true,
    'airbnb_synced_at', (select max(l.synced_at) from public.calendar_sync_log l where l.property_id = v_prop and l.source = 'airbnb' and l.status = 'ok'),
    'booking_created', coalesce((select jsonb_object_agg(c.uid, to_char(c.created_at at time zone 'utc', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"'))
                                   from public.calendar_events c
                                  where c.property_id = v_prop and c.source = 'direct' and c.status = 'confirmed'
                                    and c.checkout_date >= v_today and c.checkin_date <= v_today + 60), '{}'::jsonb),
    'guide', (select jsonb_build_object(
                'first_event_at', (select min(g.received_at) from public.guide_events g),
                'sign_ins_30d', count(*),
                'sign_ins_outside_stay_30d', count(*) filter (where q.ce_id is null
                                                                 or (q.created_at at time zone 'Asia/Manila')::date < q.ci - 3
                                                                 or (q.created_at at time zone 'Asia/Manila')::date > q.co))
                from (select s.created_at, t.checkin_date ci, t.checkout_date co, ce.id ce_id
                        from public.guide_sessions s
                        left join public.guide_threads t on t.id = s.thread_id
                        left join public.calendar_events ce on ce.id = t.calendar_event_id
                       where s.created_at > now() - interval '30 days') q));
end;
$fn$;
revoke all on function public.staff_app_facts_v1() from public, anon, authenticated, service_role;
grant execute on function public.staff_app_facts_v1() to authenticated, service_role;

-- 7. read-back: the release must have landed as written (a failure rolls everything back) ----------------------------------------------------------------------------------------------------
do $$
declare f text;
begin
  if to_regprocedure('public.concierge_no_reply_v1(text, timestamptz)') is null or to_regprocedure('public.staff_verifier_findings_v1()') is null or to_regprocedure('public.staff_site_funnel_v1(integer)') is null or to_regprocedure('public.staff_app_facts_v1()') is null
     or not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'concierge_threads' and column_name = 'no_reply_at') then
    raise exception 'quirks: a function or the no_reply_at column is missing' using errcode = '55000'; end if;
  foreach f in array array['public.concierge_no_reply_v1(text, timestamptz)', 'public.staff_verifier_findings_v1()', 'public.staff_site_funnel_v1(integer)', 'public.staff_app_facts_v1()'] loop
    if has_function_privilege('anon', f, 'execute') or not has_function_privilege('authenticated', f, 'execute') or not has_function_privilege('service_role', f, 'execute') then
      raise exception 'quirks: grants are wrong on %', f using errcode = '55000'; end if;
  end loop;
  if has_function_privilege('anon', 'public.s_cf_waiting_v1()', 'execute') or has_function_privilege('authenticated', 'public.s_cf_waiting_v1()', 'execute') or has_function_privilege('service_role', 'public.s_cf_waiting_v1()', 'execute') then
    raise exception 'quirks: a client role can run s_cf_waiting_v1' using errcode = '55000'; end if;
  if has_any_column_privilege('anon', 'public.concierge_threads', 'select') or has_any_column_privilege('authenticated', 'public.concierge_threads', 'select')
     or has_any_column_privilege('anon', 'public.concierge_threads', 'update') or has_any_column_privilege('authenticated', 'public.concierge_threads', 'update') then
    raise exception 'quirks: concierge_threads is readable or writable by a client role' using errcode = '55000'; end if;
  if pg_get_function_result(to_regprocedure('public.s_cf_waiting_v1()')) <> 'TABLE(psid text, needs_reply boolean, waiting_since timestamp with time zone)' then
    raise exception 'quirks: s_cf_waiting_v1 changed its columns' using errcode = '55000'; end if;
  perform 1 from public.s_cf_waiting_v1();   -- the rule parses and runs on the live rows
end $$;
