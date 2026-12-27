-- Rollback of 20270219000000_checkout_day_zones.sql: the cleaner sees no zones in a stay on any day, and no push about them. run-sql-on-host.sh does NOT wrap a file: this script carries its own begin/commit.
begin;
do $p$
declare v_def text; r record;
begin
  for r in select * from (values
    ('public.unit_ready_push_v1(timestamptz)', $a$'kind', r.kind$a$, $b$'kind', 'unit_ready'$b$),
    ('public.unit_ready_push_v1(timestamptz)', $a$for r in select x.property_id, x.at, x.kind from (select l.property_id, public.unit_ready_due_v1(l.property_id, p_now) at, 'unit_ready' kind from public.unit_link l
                    union all select l.property_id, public.unit_zones_due_v1(l.property_id, p_now), 'unit_zones' from public.unit_link l) x where x.at is not null loop$a$, $b$for r in select x.property_id, x.at from (select l.property_id, public.unit_ready_due_v1(l.property_id, p_now) at from public.unit_link l) x where x.at is not null loop$b$),
    ('public.unit_status_at_v1(uuid,text,timestamptz)', $a$    if v_in is not null and not v_stay then v_out := v_out - array['since', 'doors', 'zones', 'zone_since']; end if; -- the guest is in: no zones for the cleaner, also when the sensors are late
    -- checkout_day_zones: on the check-out day of the stay (Manila date) the cleaner sees the plan while the guest is still inside. No times. Never for a next guest: Home Assistant must say that the guest is in, not only the calendar.
    if p_role = 'cleaner' and v_stay and not v_early and v_in is null and (s.co at time zone 'Asia/Manila')::date = (p_now at time zone 'Asia/Manila')::date
       and v_fresh and v_net = 'ok' and coalesce(j->>'arriving', 'false') <> 'true' and (coalesce(v_mode, '') in ('guest', 'checkout_check') or coalesce(j->>'guest', 'false') = 'true')
       and jsonb_typeof(j->'stay_zones') = 'object' then
      v_out := v_out || jsonb_build_object('zones', j->'stay_zones');
    end if;
    return v_out;$a$, $b$    if v_in is not null and not v_stay then v_out := v_out - array['since', 'doors', 'zones', 'zone_since']; end if; -- the guest is in: no zones for the cleaner, also when the sensors are late
    return v_out;$b$)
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
drop function if exists public.unit_zones_due_v1(uuid, timestamptz);
drop function if exists public.staff_push_zones_recipients_v1(uuid);
delete from supabase_migrations.schema_migrations where version = '20270219000000';
commit;
