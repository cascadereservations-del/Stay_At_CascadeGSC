-- Rollback of 20270223000000_unit_off_alert.sql: no alert and no push about things that are still on. run-sql-on-host.sh does NOT wrap a file: this script carries its own begin/commit.
begin;
do $p$
declare v_def text; r record;
begin
  for r in select * from (values
    ('public.unit_ready_due_v1(uuid,timestamptz)', $a$if p_now >= s.nx - interval '120 minutes' and p_now < s.nx - interval '105 minutes' then v_at := s.nx - interval '120 minutes';$a$, $b$if p_now >= s.nx - interval '60 minutes' and p_now < s.nx - interval '45 minutes' then v_at := s.nx - interval '60 minutes';$b$),
    ('public.unit_ready_push_v1(timestamptz)', $a$'property_id', r.property_id, 'at', r.at) || r.more,$a$, $b$'property_id', r.property_id, 'at', r.at),$b$),
    ('public.unit_ready_push_v1(timestamptz)', $a$for r in select x.property_id, x.at, x.kind, x.more from (select l.property_id, public.unit_ready_due_v1(l.property_id, p_now) at, 'unit_ready' kind, '{}'::jsonb more from public.unit_link l
                    union all select l.property_id, public.unit_zones_due_v1(l.property_id, p_now), 'unit_zones', '{}' from public.unit_link l
                    union all select l.property_id, (d.o->>'at')::bigint, 'unit_off', d.o - 'at' from public.unit_link l cross join lateral (select public.unit_off_due_v1(l.property_id, p_now) o) d) x where x.at is not null loop$a$, $b$for r in select x.property_id, x.at, x.kind from (select l.property_id, public.unit_ready_due_v1(l.property_id, p_now) at, 'unit_ready' kind from public.unit_link l
                    union all select l.property_id, public.unit_zones_due_v1(l.property_id, p_now), 'unit_zones' from public.unit_link l) x where x.at is not null loop$b$),
    ('public.unit_status_at_v1(uuid,text,timestamptz)', $a$  -- unit_off_alert: what did not switch off after the check-out. Only when no guest is in or coming in.
  if v_live and not v_stay and v_mode in ('empty', 'team') and v_in is null then v_out := v_out || jsonb_build_object('off', public.unit_off_v1(j, p_now)); end if;
  if not v_mgr then
    if v_undo then$a$, $b$  if not v_mgr then
    if v_undo then$b$)
  ) v(sig, old, new) loop
    v_def := replace(pg_get_functiondef(to_regprocedure(r.sig)), chr(13), '');
    if v_def is null then raise exception '% is missing', r.sig using errcode = '55000'; end if;
    if position(replace(r.old, chr(13), '') in v_def) = 0 and position(replace(r.new, chr(13), '') in v_def) > 0 then continue; end if; -- a second run
    if (length(v_def) - length(replace(v_def, replace(r.old, chr(13), ''), ''))) / length(replace(r.old, chr(13), '')) <> 1 then
      raise exception '% is not the expected body', r.sig using errcode = '55000';
    end if;
    execute replace(v_def, replace(r.old, chr(13), ''), replace(r.new, chr(13), ''));
  end loop;
end $p$;
drop function if exists public.unit_off_due_v1(uuid, timestamptz);
drop function if exists public.unit_off_v1(jsonb, timestamptz);
delete from supabase_migrations.schema_migrations where version = '20270223000000';
commit;
