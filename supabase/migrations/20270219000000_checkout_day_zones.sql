-- checkout_day_zones_20270219 (Lloyd, 27 Dec 2026, D-501): on the check-out day staff see the zone plan while the guest is still inside, and get one push about it at 6:00 am.
--   1. unit_status_at_v1 (body of 20270218 patched): the cleaner gets zones (no times, no doors) in the stay that ends today. All other days of a stay: as before.
--   2. NEW unit_zones_due_v1: 6:00 am on the check-out day, for 60 minutes, only when the cleaner really gets a plan at that moment. Internal.
--   3. unit_ready_push_v1 (patched): also posts kind unit_zones. The function notify-staff-inbox with that kind goes live first; it sends one push for each 'at'.
--   4. NEW staff_push_zones_recipients_v1: the notice phones of owner, admin and cleaner only. The other roles see no zones. Service role only.
-- Rollback: supabase/rollbacks/20270219_checkout_day_zones.sql. Test: supabase/tests/database/checkout_day_zones.sql. No begin/commit: the apply runner wraps the file.

create or replace function public.unit_zones_due_v1(p_property_id uuid, p_now timestamptz) returns bigint
language plpgsql stable security definer set search_path = '' as $$
declare s record; d jsonb; v_at timestamptz := ((p_now at time zone 'Asia/Manila')::date + time '06:00') at time zone 'Asia/Manila';
begin
  if p_now < v_at or p_now >= v_at + interval '60 minutes' then return null; end if;
  select * into s from public.unit_stay_times_v1(p_property_id, p_now);
  if s.co is null or s.co <= p_now or (s.co at time zone 'Asia/Manila')::date <> (p_now at time zone 'Asia/Manila')::date then return null; end if;
  d := public.unit_status_at_v1(p_property_id, 'cleaner', p_now);
  if (d->>'stay')::boolean and d ? 'zones' then return extract(epoch from v_at)::bigint; end if;
  return null;
end $$;
revoke all on function public.unit_zones_due_v1(uuid, timestamptz) from public, anon, authenticated, service_role;
comment on function public.unit_zones_due_v1(uuid, timestamptz) is 'checkout_day_zones_20270219: when the push about the zones on the check-out day is due (epoch seconds of 6:00 am), or null. Internal.';

create or replace function public.staff_push_zones_recipients_v1(p_property_id uuid) returns table(id uuid, endpoint text, p256dh text, auth text)
language sql stable security definer set search_path = '' as $$
  select r.id, r.endpoint, r.p256dh, r.auth from public.staff_push_notice_recipients_v1(p_property_id) r
    join public.staff_push_subscriptions s on s.id = r.id join public.staff_access_profiles p on p.user_id = s.user_id
   where p.role::text in ('owner', 'admin', 'cleaner');
$$;
revoke all on function public.staff_push_zones_recipients_v1(uuid) from public, anon, authenticated;
grant execute on function public.staff_push_zones_recipients_v1(uuid) to service_role;
comment on function public.staff_push_zones_recipients_v1(uuid) is 'checkout_day_zones_20270219 (service role): the notice phones of the people who can see the zones.';

do $p$
declare v_def text; r record;
begin
  for r in select * from (values
    ('public.unit_status_at_v1(uuid,text,timestamptz)', $a$    if v_in is not null and not v_stay then v_out := v_out - array['since', 'doors', 'zones', 'zone_since']; end if; -- the guest is in: no zones for the cleaner, also when the sensors are late
    return v_out;$a$, $b$    if v_in is not null and not v_stay then v_out := v_out - array['since', 'doors', 'zones', 'zone_since']; end if; -- the guest is in: no zones for the cleaner, also when the sensors are late
    -- checkout_day_zones: on the check-out day of the stay (Manila date) the cleaner sees the plan while the guest is still inside. No times. Never for a next guest: Home Assistant must say that the guest is in, not only the calendar.
    if p_role = 'cleaner' and v_stay and not v_early and v_in is null and (s.co at time zone 'Asia/Manila')::date = (p_now at time zone 'Asia/Manila')::date
       and v_fresh and v_net = 'ok' and coalesce(j->>'arriving', 'false') <> 'true' and (coalesce(v_mode, '') in ('guest', 'checkout_check') or coalesce(j->>'guest', 'false') = 'true')
       and jsonb_typeof(j->'stay_zones') = 'object' then
      v_out := v_out || jsonb_build_object('zones', j->'stay_zones');
    end if;
    return v_out;$b$),
    ('public.unit_ready_push_v1(timestamptz)', $a$for r in select x.property_id, x.at from (select l.property_id, public.unit_ready_due_v1(l.property_id, p_now) at from public.unit_link l) x where x.at is not null loop$a$, $b$for r in select x.property_id, x.at, x.kind from (select l.property_id, public.unit_ready_due_v1(l.property_id, p_now) at, 'unit_ready' kind from public.unit_link l
                    union all select l.property_id, public.unit_zones_due_v1(l.property_id, p_now), 'unit_zones' from public.unit_link l) x where x.at is not null loop$b$),
    ('public.unit_ready_push_v1(timestamptz)', $a$'kind', 'unit_ready'$a$, $b$'kind', r.kind$b$)
  ) v(sig, old, new) loop
    v_def := replace(pg_get_functiondef(to_regprocedure(r.sig)), chr(13), '');
    if v_def is null then raise exception '% is missing', r.sig using errcode = '55000'; end if;
    if position(replace(r.new, chr(13), '') in v_def) > 0 then continue; end if; -- a second run
    if (length(v_def) - length(replace(v_def, replace(r.old, chr(13), ''), ''))) / length(replace(r.old, chr(13), '')) <> 1 then
      raise exception '% is not the expected body', r.sig using errcode = '55000';
    end if;
    execute replace(v_def, replace(r.old, chr(13), ''), replace(r.new, chr(13), ''));
  end loop;
end $p$;
