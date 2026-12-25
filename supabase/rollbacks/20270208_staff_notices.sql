-- rollback_20270208_staff_notices.sql: undoes 20270208000000_staff_notices.sql. Idempotent; the migration can be applied again after it.
-- run-sql-on-host.sh does NOT wrap a file: this script carries its own begin/commit. Roll the Staff app back first.
-- The seven alert functions get their earlier text back, between the same md5 guards. "Details missing" rows close; as closed rows they stay, so the wider kind check, the
-- column quiet_until and the table of marks (who tapped OK, when) stay too: nothing reads them. Links already copied to a guest keep working until they expire.
begin;
do $patch$
declare r record; v_def text; v_md5 text;
begin
  for r in select * from (values
    ('public.staff_alert_causes_v1(timestamptz)', '50c332ad0d423cdc0cb4ff8672134648', 'c12a10a6482ee526c1319deb1d96731f', array[
      $a$when d.sent_at is null and not public.stay_waits_details_v1(c.property_id, c.uid, p_now) then 'unsent' end as why$a$, $b$when d.sent_at is null then 'unsent' end as why$b$, $a$  -- details: a guest who arrives within 24 hours still owes names, IDs or the deposit (staff_notices_20270208)
  return query
    select v_prop, 'details'::text, m ->> 'id', 'Details missing' || coalesce(': ' || nullif(left(public.staff_redact_v1(split_part(btrim(m ->> 'name'), ' ', 1)), 20), ''), ''),
           'Arrives ' || w.d || ' at ' || to_char(w.t at time zone 'Asia/Manila', 'FMHH12:MI am') || '. Needs ' || public.stay_missing_words_v1(m),
           'a guest who arrives ' || w.d || ' still has details missing.', './#home'::text, false,
           (m ->> 'checkin_date')::date <= v_today and ((p_now at time zone 'Asia/Manila')::time >= time '07:00' or w.t <= p_now + interval '3 hours'), w.t - interval '24 hours', true
      from public.stay_missing_list_v1(v_prop, p_now, 1) m
      cross join lateral (select (m ->> 'at_in')::timestamptz as t, case when (m ->> 'checkin_date')::date <= v_today then 'today' else 'tomorrow' end as d) w
     where w.t > p_now and w.t <= p_now + interval '24 hours' and coalesce((m ->> 'created_at')::timestamptz, p_now - interval '1 day') <= p_now - interval '15 minutes';

  -- lock: opens only when$a$, $b$  -- lock: opens only when$b$]),
    ('public.staff_alert_fixed_v1(uuid,text,text,boolean,timestamptz)', '63383cb0b77498243a6780f533fdb7ca', 'aa4a54c3be8a84329dc9c7d6227a948a', array[
      $a$      if public.door_code_guest_in_v1(p_property_id, p_ref) is not null then return 'The guest is in.'; end if;
      if public.stay_waits_details_v1(p_property_id, p_ref, p_now) then return 'The code waits for the guest''s details.'; end if;$a$, $b$      if public.door_code_guest_in_v1(p_property_id, p_ref) is not null then return 'The guest is in.'; end if;$b$, $a$    when 'details' then
      select public.stay_missing_v1(b.id) as m into d from (select p_ref::uuid as id) b;
      return case when d.m is null then 'The stay is no longer booked.' when not (d.m ->> 'open')::boolean then 'Everything is in.' when (d.m ->> 'at_in')::timestamptz <= p_now then 'The check-in time has come.'
                  when (d.m ->> 'at_in')::timestamptz > p_now + interval '24 hours' then 'The arrival moved to a later day.' end;
    when 'danger' then return 'The warning ended.';$a$, $b$    when 'danger' then return 'The warning ended.';$b$]),
    ('public.staff_alerts_waiting_v1(uuid,timestamptz)', 'abd3f5c00c3cebd84c080565ddf93da0', '0b582ac498c0bfd43078d1dac6a58ae2', array[
      $a$from public.verifier_findings f where f.status = 'open' and f.check_id <> 'V6' and not exists$a$, $b$from public.verifier_findings f where f.status = 'open' and not exists$b$, $a$coalesce(f.source_kind, '') not in ('low_stock', 'item_request', 'guest_details', 'calendar_block'))
    union all select 'details', (select count(*) from public.stay_missing_list_v1(p_property_id, p_now) m where not exists (select 1 from public.staff_alerts a where a.kind = 'details' and a.ref = m ->> 'id' and a.closed_at is null))
    union all select 'notices', (select count(*) from public.staff_notice_todo_v1(p_property_id, p_now))$a$, $b$coalesce(f.source_kind, '') not in ('low_stock', 'item_request'))$b$]),
    ('public.staff_alert_recipients_v1(text,uuid)', 'c8c5919ee8534bf84c7a497cc7d98842', 'c9160e7fc4d612a7bf03970dc494bb58', array[
      $a$when 'everyone' then true when 'prep' then p.role in ('cleaner', 'inspector', 'supplies')$a$, $b$when 'everyone' then true$b$]),
    ('public.staff_alerts_tick_v1(timestamptz)', '037d9fa5ead6f918b0594730f447a428', 'ae6d4803180598052e77fe576a05a931', array[
      $a$    continue when a.quiet_until > p_now; -- a reminder was copied: only the guest can act now
    v_taken := a.taken_at is not null or a.gone_at is not null;$a$, $b$    v_taken := a.taken_at is not null or a.gone_at is not null;$b$, $a$  v_pushes := v_pushes || public.staff_notice_pushes_v1(p_now);
  select count(*) into v_open from public.staff_alerts s where s.closed_at is null;$a$, $b$  select count(*) into v_open from public.staff_alerts s where s.closed_at is null;$b$]),
    ('public.staff_alert_take_v1(uuid,boolean)', 'e878f5ee0f905fab14396c84cb72af57', 'd154ed6ebfc1ce81134bd6ca0f3ed91a', array[
      $a$set taken_by = null, taken_at = null, quiet_until = null where s.id = p_id$a$, $b$set taken_by = null, taken_at = null where s.id = p_id$b$]),
    ('public.staff_alerts_v1()', 'a94181980eb21466327ed85fccc0ae2b', 'bba9627de49e8ce8f27c21c2a0825276', array[
      $a$'copied_at', case when s.kind = 'details' then (select k.at from public.staff_notice_marks k where k.property_id = s.property_id and k.key = 'remind:' || s.ref) end,
                'day', case when s.kind = 'details' then public.stay_missing_v1(s.ref::uuid) ->> 'checkin_date' when s.kind in$a$, $b$'day', case when s.kind in$b$])
  ) as t(fn, md5_from, md5_to, edits) loop
    select md5(replace(p.prosrc, chr(13), '')), replace(pg_get_functiondef(p.oid), chr(13), '') into v_md5, v_def from pg_proc p where p.oid = to_regprocedure(r.fn);
    continue when v_md5 = r.md5_to or v_def is null; -- already put back, or the whole alerts release is gone
    if v_md5 is distinct from r.md5_from then
      raise exception 'staff notices: % is not a known body (md5 %): a later release changed it, undo that one first', r.fn, coalesce(v_md5, 'missing') using errcode = '55000';
    end if;
    for i in 1 .. array_length(r.edits, 1) / 2 loop
      if (length(v_def) - length(replace(v_def, r.edits[2 * i - 1], ''))) <> length(r.edits[2 * i - 1]) then
        raise exception 'staff notices: anchor % is not in % exactly once', i, r.fn using errcode = '55000';
      end if;
      v_def := replace(v_def, r.edits[2 * i - 1], r.edits[2 * i]);
    end loop;
    execute v_def;
    select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.oid = to_regprocedure(r.fn);
    if v_md5 <> r.md5_to then raise exception 'staff notices: % came out as md5 %', r.fn, v_md5 using errcode = '55000'; end if;
  end loop;
end $patch$;

do $r$
begin
  if to_regclass('public.staff_alerts') is not null then
    update public.staff_alerts set closed_at = now(), closed_how = 'fact', closed_note = 'This alert was taken out of the app.' where kind = 'details' and closed_at is null;
  end if;
end $r$;

drop function if exists public.staff_notices_v1();
drop function if exists public.staff_details_reminder_v1(uuid);
drop function if exists public.staff_notice_act_v1(text, text);
drop function if exists public.staff_notice_pushes_v1(timestamptz);
drop function if exists public.staff_notice_good_v1(uuid, timestamptz);
drop function if exists public.staff_notice_todo_v1(uuid, timestamptz);
drop function if exists public.staff_notice_cancelled_v1(uuid, timestamptz);
drop function if exists public.staff_notice_air_blocked_v1(uuid, jsonb);
drop function if exists public.stay_waits_details_v1(uuid, text, timestamptz);
drop function if exists public.stay_arrival_message_v1(jsonb, timestamptz);
drop function if exists public.stay_missing_list_v1(uuid, timestamptz, integer);
drop function if exists public.stay_missing_words_v1(jsonb);
drop function if exists public.stay_missing_v1(uuid);
drop function if exists public.stay_same_name_v1(text, text);
drop function if exists public.stay_name_words_v1(text);
commit;
