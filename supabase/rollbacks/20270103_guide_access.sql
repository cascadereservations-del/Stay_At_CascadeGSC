-- Rollback of 20270103000000_guide_access.sql (guide access: staff pass, phone keys, D-guide-access). Run by hand, only on the owner's word.
-- Restores the five replaced bodies verbatim (guide_name_classify_v1 md5 ed284e5c from 20270101000000_guide_name.sql lines 352-422; guide_name_check_v1 md5 70d85736, staff_guide_names_v1 084aeeee, staff_guide_name_decide_v1 0561cdd1 from 20270101000000_guide_name.sql;
-- guide_secrets_v1 md5 01aa2786 from 20261207000000_guide_v9_secrets.sql), then removes the objects of the release.
-- Sessions already minted from a key stay valid under the old rules until they expire (they are ordinary guide_sessions / guide_staff_sessions rows). Phone keys stop working at once.
-- Rows that carried a pass go back to plain pending rows (the pass columns go away with the columns).
begin;

-- 1. the five old bodies
create or replace function public.guide_name_check_v1(p_pass text, p_need boolean default false)
returns jsonb language plpgsql volatile security definer set search_path = '' set lock_timeout = '2s' as $fn$
declare
  v_today date := (now() at time zone 'Asia/Manila')::date;
  v_guest constant jsonb := '{"ok": true, "state": "guest"}'::jsonb;
  n public.guide_name_signins%rowtype; v_ce record; v_chain jsonb; v_end date; v_mode text; v_cls jsonb; v_open jsonb; v_token text; v_fut boolean; v_nh text;
  v_over boolean := false; v_n int; v_dm int := 0; v_am int := 0; v_ev uuid; v_sci date; v_sco date; v_live boolean; v_old text[]; v_exp timestamptz; v_have jsonb;
begin
  if p_pass is null or p_pass !~ '^[a-f0-9]{64}$' then return v_guest; end if;
  select * into n from public.guide_name_signins where pass_hash = encode(extensions.digest(p_pass, 'sha256'), 'hex') for update;
  if not found then return v_guest; end if;
  if n.checks_day is distinct from v_today then
    update public.guide_name_signins set checks_day = v_today, checks_n = 1, last_seen_at = now() where id = n.id;
  elsif n.checks_n >= 120 then
    v_over := true;
  else
    update public.guide_name_signins set checks_n = checks_n + 1, last_seen_at = now() where id = n.id;
  end if;

  if n.status = 'ended' then return jsonb_build_object('ok', true, 'state', 'closed'); end if;
  if n.status = 'blocked' then
    if n.block_until is null or n.block_until > now() then return jsonb_build_object('ok', true, 'state', 'blocked'); end if;
    if not v_over then update public.guide_name_signins set status = 'ended' where id = n.id; end if;
    return jsonb_build_object('ok', true, 'state', 'closed');
  end if;

  if n.status = 'pending' then
    if n.first_seen_at + interval '24 hours' <= now() then
      if not v_over then update public.guide_name_signins set status = 'ended' where id = n.id; end if;        -- past 120 checks nothing is written, the answer is the same
      return jsonb_build_object('ok', true, 'state', 'closed');
    end if;
    if v_over then return v_guest; end if;
    v_mode := public.guide_name_mode_v1();
    -- A6.2: a key with a character outside a-z and space is a name in another script (or a mixed one): it never opens by itself, whatever its a-z letters match
    if v_mode = 'off' or n.name_key is null or n.name_key !~ '^[a-z ]*$' then return v_guest; end if;
    v_cls := public.guide_name_classify_v1(n.name_key);
    v_open := v_cls->'open';
    if jsonb_array_length(v_open) >= 2 then
      update public.guide_name_signins set level = 'two', calendar_event_id = null, stay_checkin = null, stay_checkout = null where id = n.id and (level <> 'two' or calendar_event_id is not null);
      return v_guest;
    elsif jsonb_array_length(v_open) = 1 or jsonb_typeof(v_cls->'future') = 'object' then
      v_fut := jsonb_array_length(v_open) = 0;
      v_chain := case when v_fut then v_cls->'future' else v_open->0 end;
      v_ev := (v_chain->>'head_id')::uuid; v_sci := (v_chain->>'head_checkin')::date; v_sco := (v_chain->>'end_checkout')::date;
      if v_mode = 'approve_all' or n.level = 'held' then
        -- held never opens by itself; approve_all waits for a tap. The booking picked is kept current.
        update public.guide_name_signins set calendar_event_id = v_ev, stay_checkin = v_sci, stay_checkout = v_sco,
               level = case when v_mode = 'approve_all' then 'clear' else level end,
               typed_name = case when v_mode = 'approve_all' then null else typed_name end       -- a clear row stores no typed text
         where id = n.id and (calendar_event_id is distinct from v_ev or stay_checkin is distinct from v_sci or stay_checkout is distinct from v_sco);
        return v_guest;
      end if;
      -- level none, near, two or clear: the same guess limit as a typed name, not counting this row's own name (a booking that arrives after the name was typed is a late booking, not a guess)
      v_nh := case when n.name_key is not null and n.addr_key is not null then left(md5(n.name_key || n.addr_key), 16) end;
      if n.device_hash is not null then
        select count(distinct split_part(a.client, ':', 3)) into v_dm from public.guide_auth_attempts a
         where a.client like 'gnd:' || n.device_hash || ':%:m' and a.at > now() - interval '24 hours' and split_part(a.client, ':', 3) is distinct from v_nh; end if;
      if n.addr_key is not null then
        select count(distinct split_part(a.client, ':', 3)) into v_am from public.guide_auth_attempts a
         where a.client like 'gna:' || n.addr_key || ':%:m' and a.at > now() - interval '24 hours' and split_part(a.client, ':', 3) is distinct from v_nh; end if;
      if v_dm >= 2 or v_am >= 3 then
        update public.guide_name_signins set level = 'held', calendar_event_id = v_ev, stay_checkin = v_sci, stay_checkout = v_sco where id = n.id;
        return v_guest;
      end if;
      if v_fut then
        -- recognised, opens nothing early
        update public.guide_name_signins set status = 'matched', level = 'clear', typed_name = null, calendar_event_id = v_ev, stay_checkin = v_sci, stay_checkout = v_sco where id = n.id;
        return v_guest;
      end if;
      -- stay cap: 6 devices per stay per 24 hours (A3.2), counted when a token is minted
      perform pg_advisory_xact_lock(hashtext('guide_name_stay:' || v_ev::text));
      if public.guide_name_devices_v1(v_ev, n.device_hash, n.id) >= 6 then
        update public.guide_name_signins set level = 'held', calendar_event_id = v_ev, stay_checkin = v_sci, stay_checkout = v_sco where id = n.id;
        return v_guest;
      end if;
      update public.guide_name_signins set status = 'matched', level = 'clear', typed_name = null, calendar_event_id = v_ev, stay_checkin = v_sci, stay_checkout = v_sco where id = n.id;
      v_token := public.guide_name_mint_v1(n.id, v_ev, v_sci, v_sco, v_chain->>'first_name', v_chain->>'head_raw', 'name');
      if v_token is null then return v_guest; end if;
      return jsonb_build_object('ok', true, 'state', 'active', 'token', v_token) || public.guide_name_keys_v1(v_chain);
    elsif jsonb_typeof(v_cls->'near') = 'object' and n.level = 'none' then
      v_chain := v_cls->'near';
      update public.guide_name_signins set level = 'near', calendar_event_id = (v_chain->>'head_id')::uuid, stay_checkin = (v_chain->>'head_checkin')::date,
             stay_checkout = (v_chain->>'end_checkout')::date where id = n.id;
    end if;
    return v_guest;
  end if;

  -- matched or approved: re-read the stay
  select ce.status, ce.checkin_date into v_ce from public.calendar_events ce where ce.id = n.calendar_event_id;
  v_chain := case when n.calendar_event_id is null then null else public.guide_name_chain_v1(n.calendar_event_id) end;
  if v_chain is null or v_ce.checkin_date is null then return v_guest; end if;          -- cancelled, blocked or gone: the token is already dead (liveness rule)
  v_end := (v_chain->>'end_checkout')::date;
  if v_end + 1 < v_today then
    update public.guide_name_signins set status = 'ended' where id = n.id;
    return jsonb_build_object('ok', true, 'state', 'closed');
  end if;
  if v_over then
    -- past 120 checks: no writes, no token. The stay keys only for a stay open now whose pass already holds a live session on the stay's current dates.
    if v_today >= v_ce.checkin_date - 3 and v_ce.checkin_date = n.stay_checkin
       and exists (select 1 from public.guide_sessions s where s.name_signin_id = n.id and s.expires_at > now()) then
      return jsonb_build_object('ok', true, 'state', 'active', 'token', null) || public.guide_name_keys_v1(v_chain);
    end if;
    return v_guest;
  end if;
  v_exp := ((v_end + 2)::timestamp at time zone 'Asia/Manila');
  if v_ce.checkin_date is distinct from n.stay_checkin then
    -- the stay moved: its old sessions end, the row follows the new dates, a new session is minted when the new window is open
    update public.guide_sessions set expires_at = now() where name_signin_id = n.id and expires_at > now();
    update public.guide_name_signins set stay_checkin = v_ce.checkin_date, stay_checkout = v_end where id = n.id;
    n.stay_checkin := v_ce.checkin_date;
  elsif v_end is distinct from n.stay_checkout then
    -- the stay got shorter or longer: live sessions follow it
    update public.guide_sessions set expires_at = v_exp where name_signin_id = n.id and expires_at > now();
    update public.guide_name_signins set stay_checkout = v_end where id = n.id;
  end if;
  if v_today < n.stay_checkin - 3 then return v_guest; end if;
  select exists (select 1 from public.guide_sessions s where s.name_signin_id = n.id and s.expires_at > now()) into v_live;
  if v_live then
    v_have := jsonb_build_object('ok', true, 'state', 'active', 'token', null) || public.guide_name_keys_v1(v_chain);
    if p_need is not true then return v_have; end if;
    -- A7.1: the phone lost its token (the pass proves it is the same phone): a fresh one replaces it, under the same limits; over a limit the old sessions are left alone
    v_mode := public.guide_name_mode_v1();
    if v_mode = 'off' or (v_mode = 'approve_all' and n.status = 'matched') then return v_have; end if;
    select count(*) into v_n from public.guide_sessions s where s.name_signin_id = n.id and s.created_at > now() - interval '1 day';
    if v_n >= 6 then return v_have; end if;
    perform pg_advisory_xact_lock(hashtext('guide_name_stay:' || n.calendar_event_id::text));
    select array_agg(s.token_hash) into v_old from public.guide_sessions s where s.name_signin_id = n.id and s.expires_at > now();
    v_token := public.guide_name_mint_v1(n.id, n.calendar_event_id, v_ce.checkin_date, v_end, v_chain->>'first_name', v_chain->>'head_raw',
                                         case when n.status = 'approved' then 'approved' else 'name' end);
    if v_token is null then return v_have; end if;
    update public.guide_sessions set expires_at = now() where token_hash = any (v_old);
    return jsonb_build_object('ok', true, 'state', 'active', 'token', v_token) || public.guide_name_keys_v1(v_chain);
  end if;
  -- no live session: a new token only when the mode allows it (A3.3), the day's 6 tokens per pass are not used up and the stay has under 6 devices (A3.2)
  v_mode := public.guide_name_mode_v1();
  if v_mode = 'off' then return v_guest; end if;
  if v_mode = 'approve_all' and n.status = 'matched' then
    -- in approve_all a name waits for a tap: the matched row goes back to pending, level clear, with a fresh 24 hours
    update public.guide_name_signins set status = 'pending', level = 'clear', first_seen_at = now() where id = n.id;
    return v_guest;
  end if;
  select count(*) into v_n from public.guide_sessions s where s.name_signin_id = n.id and s.created_at > now() - interval '1 day';
  if v_n >= 6 then return v_guest; end if;
  perform pg_advisory_xact_lock(hashtext('guide_name_stay:' || n.calendar_event_id::text));
  -- an approved row is never refused by the 6-device cap (A4.2: an admin decided it; the 6 tokens a day and the 20 sessions a stay still hold); a matched row over it is held for a tap
  if n.status <> 'approved' and public.guide_name_devices_v1(n.calendar_event_id, n.device_hash, n.id) >= 6 then
    update public.guide_name_signins set status = 'pending', level = 'held', first_seen_at = now() where id = n.id;
    return v_guest;
  end if;
  v_token := public.guide_name_mint_v1(n.id, n.calendar_event_id, v_ce.checkin_date, v_end, v_chain->>'first_name', v_chain->>'head_raw',
                                       case when n.status = 'approved' then 'approved' else 'name' end);
  if v_token is null then return v_guest; end if;
  return jsonb_build_object('ok', true, 'state', 'active', 'token', v_token) || public.guide_name_keys_v1(v_chain);
exception when lock_not_available or deadlock_detected then
  return jsonb_build_object('ok', false, 'outcome', 'slow_down');       -- A6.1: the page keeps what is on the phone for this answer
end;
$fn$;
revoke all on function public.guide_name_check_v1(text,boolean) from public, anon, authenticated, service_role;
grant execute on function public.guide_name_check_v1(text,boolean) to anon, authenticated;

create or replace function public.staff_guide_names_v1(p_property_id uuid default '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'::uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $fn$
declare
  v_today date := (now() at time zone 'Asia/Manila')::date;
  v_mode text := public.guide_name_mode_v1();
begin
  if not coalesce(public.current_staff_authorized('manage_guest_inbox', p_property_id), false) then
    raise exception using errcode = '42501', message = 'staff access denied'; end if;
  if p_property_id is distinct from '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'::uuid then
    return jsonb_build_object('names', '[]'::jsonb, 'stays', '[]'::jsonb, 'fuse', false, 'mode', v_mode, 'single_property', true); end if;
  return jsonb_build_object(
    'names', coalesce((
      select jsonb_agg(e.j order by e.fl, e.fs, e.id) from (
        select x.first_seen_at as fs, x.id, x.fl,
               jsonb_build_object(
                 'id', x.id,
                 'typed_name', coalesce(x.typed_name, initcap(x.name_key)),
                 'level', x.level,
                 'note', case x.level
                           when 'clear' then case when v_mode = 'approve_all' then 'Matches a booking. Approve-all mode is on.' else 'Matches a booking.' end
                           when 'near' then 'Close to a name on a booking.'
                           when 'two' then 'Matches two stays in the window.'
                           when 'held' then case when x.nd >= 2 or x.na >= 3 then 'Matched after ' || greatest(x.nd, x.na) || ' other names.' else 'Many phones for this stay today.' end
                           else 'No booking name looks like this.' end,
                 'first_seen_at', x.first_seen_at,
                 'closes_at', x.first_seen_at + interval '24 hours',
                 'phones', x.phones,
                 'likely', case when ce.id is null then null else jsonb_build_object('calendar_event_id', ce.id, 'guest_name', ce.guest_name,
                             'checkin_date', coalesce(x.stay_checkin, ce.checkin_date), 'checkout_date', coalesce(x.stay_checkout, ce.checkout_date),
                             'in_house', v_today between coalesce(x.stay_checkin, ce.checkin_date) and coalesce(x.stay_checkout, ce.checkout_date)) end) as j
          from (
            select distinct on (p.gk) p.*,
                   (select count(distinct coalesce(q.device_hash, q.id::text)) from (
                      select s.* , case when public.guide_name_filler_v1(public.guide_name_words_v1(s.name_key)) then s.id::text else s.name_key end as gk
                        from public.guide_name_signins s where s.property_id = p_property_id and s.status = 'pending' and s.first_seen_at + interval '24 hours' > now()) q
                     where q.gk = p.gk) as phones,
                   (select count(distinct split_part(a.client, ':', 3)) from public.guide_auth_attempts a
                     where p.device_hash is not null and a.client like 'gnd:' || p.device_hash || ':%:m' and a.at between p.first_seen_at - interval '24 hours' and p.first_seen_at) as nd,
                   (select count(distinct split_part(a.client, ':', 3)) from public.guide_auth_attempts a
                     where p.addr_key is not null and a.client like 'gna:' || p.addr_key || ':%:m' and a.at between p.first_seen_at - interval '24 hours' and p.first_seen_at) as na
              from (
                select s.*, case when public.guide_name_filler_v1(public.guide_name_words_v1(s.name_key)) then s.id::text else s.name_key end as gk,
                       public.guide_name_filler_v1(public.guide_name_words_v1(s.name_key)) as fl
                  from public.guide_name_signins s
                 where s.property_id = p_property_id and s.status = 'pending' and s.first_seen_at + interval '24 hours' > now()) p
             order by p.gk, p.first_seen_at, p.id) x
          left join public.calendar_events ce on ce.id = x.calendar_event_id
         order by x.fl, x.first_seen_at, x.id limit 20) e), '[]'::jsonb),
    'stays', coalesce((
      select jsonb_agg(z.j order by z.in_house desc, z.ci, z.id) from (
        select h.id, h.checkin_date as ci, (v_today between h.checkin_date and (ch.c->>'end_checkout')::date) as in_house,
               jsonb_build_object('calendar_event_id', h.id, 'guest_name', h.guest_name, 'checkin_date', h.checkin_date, 'checkout_date', (ch.c->>'end_checkout')::date,
                 'in_house', v_today between h.checkin_date and (ch.c->>'end_checkout')::date, 'opens_on', h.checkin_date - 3) as j
          from public.calendar_events h
          cross join lateral (select public.guide_name_chain_v1(h.id) as c) ch
         where h.property_id = p_property_id and h.status = 'confirmed' and h.checkin_date <= v_today + 30 and h.checkout_date >= v_today - 120
           and not exists (select 1 from public.calendar_events a where a.property_id = h.property_id and a.status = 'confirmed' and a.id <> h.id
                              and a.checkout_date = h.checkin_date and public.stay_same_guest_v1(a.id, h.id))
           and ch.c is not null and (ch.c->>'end_checkout')::date + 1 >= v_today
         order by in_house desc, ci, h.id limit 12) z), '[]'::jsonb),
    'fuse', public.guide_name_people_v1() >= 40,
    'mode', v_mode);
end;
$fn$;

create or replace function public.staff_guide_name_decide_v1(p_id uuid, p_action text, p_calendar_event_id uuid default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $fn$
declare
  v_prop constant uuid := '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
  v_today date := (now() at time zone 'Asia/Manila')::date;
  n public.guide_name_signins%rowtype; v_filler boolean; v_ids uuid[]; v_aff int := 0; v_new text; v_before text; v_chain jsonb; v_ev uuid; v_end date; v_head uuid; v_ci date;
  d record; v_cls jsonb;
begin
  if not coalesce(public.current_staff_authorized('manage_guest_inbox', v_prop), false) then
    raise exception using errcode = '42501', message = 'staff access denied'; end if;
  if p_action is null or p_action not in ('approve', 'block', 'reopen') then
    raise exception using errcode = '22023', message = 'guide name action'; end if;
  select * into n from public.guide_name_signins where id = p_id;
  if not found or n.property_id <> v_prop then return jsonb_build_object('ok', false, 'reason', 'not_found', 'status', null); end if;
  v_filler := n.name_key is not null and public.guide_name_filler_v1(public.guide_name_words_v1(n.name_key));
  perform 1 from public.guide_name_signins s
   where s.id = p_id or (not v_filler and n.name_key is not null and s.name_key = n.name_key and s.property_id = v_prop)
   order by s.id for update;
  select * into n from public.guide_name_signins where id = p_id;       -- re-read under the lock: a second admin may have decided first
  v_before := n.status;
  if (p_action = 'approve' and n.status = 'approved') or (p_action = 'block' and n.status = 'blocked') or (p_action = 'reopen' and n.status = 'pending') then
    return jsonb_build_object('ok', true, 'status', n.status, 'affected', 0, 'already', true); end if;
  if (p_action = 'approve' and n.status <> 'pending') or (p_action = 'block' and n.status not in ('pending', 'approved', 'matched'))
     or (p_action = 'reopen' and n.status not in ('blocked', 'approved')) then
    return jsonb_build_object('ok', false, 'reason', 'decided', 'status', n.status); end if;

  -- the rows this action reaches (this row always; the same name only for a name that is not a filler)
  select array_agg(s.id order by s.id) into v_ids from public.guide_name_signins s
   where s.id = p_id
      or (not v_filler and n.name_key is not null and s.property_id = v_prop and s.name_key = n.name_key and (
            (p_action = 'approve' and s.status = 'pending' and s.first_seen_at + interval '24 hours' > now())
         or (p_action = 'block' and n.status = 'pending' and s.status = 'pending')
         or (p_action = 'block' and n.status <> 'pending' and s.status in ('approved', 'matched') and s.calendar_event_id is not distinct from n.calendar_event_id)
         or (p_action = 'reopen' and n.status = 'blocked' and s.status = 'blocked' and s.decided_at is not distinct from n.decided_at)
         or (p_action = 'reopen' and n.status = 'approved' and s.status = 'approved' and s.calendar_event_id is not distinct from n.calendar_event_id)));

  if p_action = 'approve' then
    if n.first_seen_at + interval '24 hours' <= now() then
      update public.guide_name_signins set status = 'ended' where id = p_id;
      return jsonb_build_object('ok', false, 'reason', 'decided', 'status', 'ended'); end if;
    v_ev := coalesce(p_calendar_event_id, n.calendar_event_id);
    v_chain := case when v_ev is null then null else public.guide_name_chain_v1(v_ev) end;
    if v_chain is null or (v_chain->>'end_checkout')::date + 1 < v_today then
      return jsonb_build_object('ok', false, 'reason', 'stay', 'status', n.status); end if;
    v_head := (v_chain->>'head_id')::uuid; v_end := (v_chain->>'end_checkout')::date; v_ci := (v_chain->>'head_checkin')::date;
    update public.guide_name_signins set status = 'approved', calendar_event_id = v_head, stay_checkin = v_ci, stay_checkout = v_end,
           decided_at = now(), decided_by = auth.uid(), block_until = null
     where id = any (v_ids) and status = 'pending';
    get diagnostics v_aff = row_count;
    v_new := 'approved'; v_ev := v_head;
  elsif p_action = 'block' then
    update public.guide_name_signins set status = 'blocked', block_until = now() + interval '7 days', decided_at = now(), decided_by = auth.uid()
     where id = any (v_ids) and status in ('pending', 'approved', 'matched');
    get diagnostics v_aff = row_count;
    update public.guide_sessions set expires_at = now() where name_signin_id = any (v_ids) and expires_at > now();
    v_new := 'blocked'; v_ev := n.calendar_event_id;
  else
    update public.guide_name_signins set status = 'pending', block_until = null, decided_at = null, decided_by = null, first_seen_at = now()
     where id = any (v_ids) and status in ('blocked', 'approved');
    get diagnostics v_aff = row_count;
    update public.guide_sessions set expires_at = now() where name_signin_id = any (v_ids) and expires_at > now();
    v_new := 'pending'; v_ev := n.calendar_event_id;
  end if;
  if p_action in ('block', 'reopen') and v_before = 'approved' and n.calendar_event_id is not null then
    -- A3.7: a row that matched this stay only through the approved name goes back to pending and its sessions end. Each matched row of the stay is matched again without the approved name.
    for d in select s.id, s.name_key from public.guide_name_signins s
              where s.status = 'matched' and s.calendar_event_id = n.calendar_event_id and s.name_key is not null and s.id <> all (v_ids)
              order by s.id for update loop
      v_cls := public.guide_name_classify_v1(d.name_key);
      if not (exists (select 1 from jsonb_array_elements(v_cls->'open') e where (e->>'head_id')::uuid = n.calendar_event_id)
              or (jsonb_typeof(v_cls->'future') = 'object' and (v_cls->'future'->>'head_id')::uuid = n.calendar_event_id)) then
        update public.guide_name_signins set status = 'pending', level = 'none', first_seen_at = now() where id = d.id;
        update public.guide_sessions set expires_at = now() where name_signin_id = d.id and expires_at > now();
        v_aff := v_aff + 1;
      end if;
    end loop;
  end if;
  insert into public.admin_audit_log(property_id, entity_table, entity_id, action, before_state, after_state, reason, actor_user_id)
  values (v_prop, 'guide_name_signins', p_id, 'update', jsonb_build_object('status', v_before),
          jsonb_build_object('status', v_new, 'calendar_event_id', v_ev, 'affected', v_aff), 'Guide name ' || p_action, auth.uid());
  return jsonb_build_object('ok', true, 'status', v_new, 'affected', v_aff, 'already', false);
end;
$fn$;
revoke all on function public.staff_guide_names_v1(uuid), public.staff_guide_name_decide_v1(uuid, text, uuid) from public, anon, authenticated, service_role;
grant execute on function public.staff_guide_names_v1(uuid), public.staff_guide_name_decide_v1(uuid, text, uuid) to authenticated;

create or replace function public.guide_secrets_v1(p_token text) returns jsonb
language plpgsql volatile security definer set search_path = '' as $$
declare v_kind text;
begin
  if p_token is null or char_length(p_token) not between 32 and 128 then
    return jsonb_build_object('ok', false);
  end if;
  if public.guide_token_thread_v1(p_token) is not null then
    v_kind := 'guest';
  else
    select 'staff' into v_kind from public.guide_staff_sessions s
     where s.token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex') and s.expires_at > now()
       and s.pin_fp = md5(coalesce((select a.value #>> '{}' from public.app_settings a where a.key = 'admin_pin_hash'), ''));
  end if;
  if v_kind is null then
    return jsonb_build_object('ok', false);
  end if;
  return jsonb_build_object('ok', true, 'kind', v_kind,
    'wifi_ssid',      (select a.value #>> '{}' from public.app_settings a where a.key = 'wifi_ssid'),
    'wifi_password',  (select a.value #>> '{}' from public.app_settings a where a.key = 'wifi_password'),
    'onground_name',  (select a.value #>> '{}' from public.app_settings a where a.key = 'onground_name'),
    'onground_phone', (select a.value #>> '{}' from public.app_settings a where a.key = 'onground_phone'));
end;
$$;
revoke all on function public.guide_secrets_v1(text) from public, anon, authenticated, service_role;
grant execute on function public.guide_secrets_v1(text) to anon, authenticated;

-- guide_name_classify_v1: the 20270101 body (recent = a chain that ended within 14 days; internal, postgres only)
create or replace function public.guide_name_classify_v1(p_key text) returns jsonb
language plpgsql stable set search_path = '' as $fn$
declare
  v_prop constant uuid := '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
  v_today date := (now() at time zone 'Asia/Manila')::date;
  c record; r record; v_chain jsonb; v_head uuid; v_best int; v_rows jsonb := '[]'::jsonb;
  v_open jsonb := '[]'::jsonb; v_future jsonb; v_recent boolean := false; v_near jsonb; v_ci date; v_end date;
begin
  if public.guide_name_filler_v1(public.guide_name_words_v1(p_key)) or cardinality(public.guide_name_words_v1(p_key)) = 0 then
    return jsonb_build_object('open', '[]'::jsonb, 'future', null, 'recent', false, 'near', null);
  end if;
  for c in
    select ce.id, ce.guest_name as n1, ar.guest_name as n2, bi.guest_name as n3, coalesce(ar.guest_id, bi.guest_id) as gid
      from public.calendar_events ce
      left join public.airbnb_reservations ar on ar.id = ce.linked_reservation_id
      left join public.booking_inquiries bi on bi.id = public.stay_uid_inquiry_v1(ce.uid)
     where ce.property_id = v_prop and ce.status = 'confirmed' and ce.checkout_date >= v_today - 14 and ce.checkin_date <= v_today + 400
  loop
    v_chain := public.guide_name_chain_v1(c.id);
    if v_chain is null then continue; end if;
    v_head := (v_chain->>'head_id')::uuid;
    select max(public.guide_name_rate_v1(p_key, q.x)) into v_best from (
      select c.n1 as x
      union all select c.n2
      union all select c.n3
      union all select g.name from public.guests g where g.id = c.gid
      union all select d.display_name from public.guest_profile_details d where d.guest_id = c.gid
      union all select k.name from public.guest_companions k where k.guest_id = c.gid
      union all select s.name_key from public.guide_name_signins s
                 where s.status = 'approved' and s.calendar_event_id = v_head and s.name_key ~ '^[a-z ]+$'
                   and not public.guide_name_filler_v1(public.guide_name_words_v1(s.name_key))
    ) q where q.x is not null;
    if coalesce(v_best, 0) >= 1 then
      v_rows := v_rows || jsonb_build_object('h', v_head, 'r', v_best, 'c', v_chain);
    end if;
  end loop;
  for r in
    select t.h, max(t.r) as rate, (array_agg(t.c))[1] as c
      from jsonb_to_recordset(v_rows) as t(h uuid, r int, c jsonb)
     group by t.h
     order by (case when ((array_agg(t.c))[1]->>'head_checkin')::date <= v_today then 0 else 1 end), ((array_agg(t.c))[1]->>'head_checkin')::date, t.h
  loop
    v_ci := (r.c->>'head_checkin')::date; v_end := (r.c->>'end_checkout')::date;
    if r.rate = 2 then
      if v_today >= v_ci - 3 and v_today <= v_end + 1 then v_open := v_open || r.c;
      elsif v_today < v_ci - 3 then
        if v_future is null then v_future := r.c; end if;
      elsif v_today > v_end + 1 then v_recent := true;
      end if;
    elsif r.rate = 1 and v_near is null and v_today >= v_ci - 3 and v_today <= v_end + 1 then
      v_near := r.c;
    end if;
  end loop;
  return jsonb_build_object('open', v_open, 'future', v_future, 'recent', v_recent, 'near', v_near);
end;
$fn$;
revoke all on function public.guide_name_classify_v1(text) from public, anon, authenticated, service_role;

-- 2. the new functions (callers first)
drop function if exists public.staff_guide_access_flag_v1(text, boolean);
drop function if exists public.staff_guide_device_decide_v1(uuid, text);
drop function if exists public.staff_guide_devices_v1(uuid);
drop function if exists public.guide_staff_device_v1(text);
drop function if exists public.guide_staff_device_request_v1(text, text);
drop function if exists public.guide_device_forget_v1(text);
drop function if exists public.guide_device_open_v1(text);
drop function if exists public.guide_device_enrol_v1(text);
drop function if exists public.guide_device_scrub_v1();
drop function if exists public.guide_device_end_v1(uuid);
drop function if exists public.guide_addr_limited_v1();
drop function if exists public.guide_name_reach_v1(public.guide_name_signins);
drop function if exists public.guide_name_window_v1(timestamptz, timestamptz);
drop function if exists public.guide_staff_pin_fp_v1();
drop function if exists public.guide_access_on_v1(text);

-- 3. table, columns, policies, setting
drop table if exists public.guide_devices;
drop index if exists public.guide_name_signins_grant_idx;
alter table public.guide_name_signins drop column if exists grant_until, drop column if exists grant_n, drop column if exists granted_by, drop column if exists granted_at;
drop policy if exists app_settings_guide_access_closed_anon on public.app_settings;
drop policy if exists app_settings_guide_access_closed_sel on public.app_settings;
drop policy if exists app_settings_guide_access_closed_ins on public.app_settings;
drop policy if exists app_settings_guide_access_closed_upd on public.app_settings;
drop policy if exists app_settings_guide_access_closed_del on public.app_settings;
delete from public.app_settings where key = 'guide_access';

-- 4. read-back
do $$
begin
  if to_regprocedure('public.guide_device_open_v1(text)') is not null or to_regclass('public.guide_devices') is not null
     or exists (select 1 from public.app_settings where key = 'guide_access') then
    raise exception 'guide_access rollback: objects remain' using errcode = '55000'; end if;
  if md5(replace((select prosrc from pg_proc where oid = 'public.guide_name_check_v1(text,boolean)'::regprocedure), E'\r', '')) <> '70d85736fff93035e7e55f6098927034'
     or md5(replace((select prosrc from pg_proc where oid = 'public.staff_guide_names_v1(uuid)'::regprocedure), E'\r', '')) <> '084aeeee604bd1097659bad80a242202'
     or md5(replace((select prosrc from pg_proc where oid = 'public.staff_guide_name_decide_v1(uuid,text,uuid)'::regprocedure), E'\r', '')) <> '0561cdd15db0c8c283d6f1892aa751ff'
     or md5(replace((select prosrc from pg_proc where oid = 'public.guide_secrets_v1(text)'::regprocedure), E'\r', '')) <> '01aa27865586bbdc3fd6918269448586'
     or md5(replace((select prosrc from pg_proc where oid = 'public.guide_name_classify_v1(text)'::regprocedure), E'\r', '')) <> 'ed284e5c9d6a80dc2936e2e13a7fb389' then
    raise exception 'guide_access rollback: an old body was not restored exactly' using errcode = '55000'; end if;
end $$;

commit;
