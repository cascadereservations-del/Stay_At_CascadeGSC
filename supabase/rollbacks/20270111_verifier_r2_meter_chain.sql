-- Rollback of 20270111000000_verifier_r2_meter_chain.sql (verifier Release 2). Restores the live meter_guard_findings_v1 body verbatim (md5 of prosrc with CR stripped 59440c0c354e3e19a7ce457bebc05b0a).
-- Only that one function changed, so only it is restored. Grants as live: service_role only.
begin;

create or replace function public.meter_guard_findings_v1(p_property_id uuid default null, p_now timestamptz default now())
returns table (reading_id uuid, kind text, severity text, details jsonb)
language sql
stable
security definer
set search_path to ''
as $fn$
with
base as (
  select m.id, m.session_id, m.property_id, m.recorded_at, m.meter_flag, m.electric_prev, m.electric_curr, m.electric_delta, m.water_prev, m.water_curr, m.water_delta,
         cs.checkout_date, cs.nights_stayed, (m.recorded_at at time zone 'Asia/Manila')::date rec_day,
         m.read_at, m.read_at_source, m.meter_notes,
         (coalesce(m.read_at, m.recorded_at) at time zone 'Asia/Manila')::date read_day,
         coalesce(cs.checkout_date, (coalesce(m.read_at, m.recorded_at) at time zone 'Asia/Manila')::date) cd,
         public.meter_counted_v1(m) counted
    from public.meter_readings m left join public.cleaning_sessions cs on cs.id = m.session_id
   where (p_property_id is null or m.property_id = p_property_id)
),
elig as (
  select b.id, b.session_id, b.property_id, b.recorded_at, b.cd, b.meter_flag, b.electric_prev, b.water_prev, b.electric_delta, b.water_delta,
         coalesce(b.electric_curr, b.electric_prev + b.electric_delta) ec,
         coalesce(b.water_curr, b.water_prev + b.water_delta) wc,
         lag(coalesce(b.electric_curr, b.electric_prev + b.electric_delta)) over w pe,
         lag(coalesce(b.water_curr, b.water_prev + b.water_delta)) over w pw,
         lag(b.cd) over w pcd
    from base b
   where b.counted and b.electric_prev > 0 and b.water_prev > 0 and b.electric_delta >= 0 and b.water_delta >= 0
  window w as (partition by b.property_id order by b.electric_prev, coalesce(b.electric_curr, b.electric_prev + b.electric_delta), b.cd, b.recorded_at, b.id)
),
med as (
  select e.property_id, count(*) n,
         percentile_cont(0.5) within group (order by e.electric_delta / greatest(1, e.cd - e.pcd)) filter (where e.electric_delta > 0) ke,
         percentile_cont(0.5) within group (order by e.water_delta / greatest(1, e.cd - e.pcd)) filter (where e.water_delta > 0) kw
    from elig e
   where e.pcd is not null and e.recorded_at >= p_now - interval '60 days'
   group by e.property_id
),
late as (
  select b.*, (b.rec_day - coalesce(b.checkout_date, b.read_day)) nd
    from base b
   where b.meter_flag is null and b.recorded_at >= p_now - interval '30 days'
)
select e.id as reading_id, 'meter_chain_broken'::text as kind, 'red'::text as severity,
       jsonb_build_object('session_id', e.session_id, 'checkout', e.cd, 'reading', e.ec, 'prev', e.electric_prev, 'before', e.pe,
                          'water_prev', e.water_prev, 'water_before', e.pw,
                          'meter', case when abs(e.electric_prev - e.pe) > 0.5 and abs(e.water_prev - e.pw) > 0.01 then 'both'
                                        when abs(e.electric_prev - e.pe) > 0.5 then 'electric' else 'water' end) as details
  from elig e
 where e.meter_flag is null and e.pe is not null and (abs(e.electric_prev - e.pe) > 0.5 or abs(e.water_prev - e.pw) > 0.01)
union all
select b.id, 'meter_photo_date', 'yellow',
       jsonb_build_object('session_id', b.session_id, 'checkout', b.checkout_date, 'taken', b.read_day, 'source', b.read_at_source)
  from base b
 where b.meter_flag is null and b.recorded_at >= p_now - interval '30 days'
   and ((b.checkout_date is not null and b.read_at_source in ('photo_exif', 'photo_file') and (b.read_day < b.checkout_date - 1 or b.read_day > b.checkout_date + 3))
        or 'photo_time_off' = any (b.meter_notes))
union all
select b.id, 'meter_same_number', 'yellow',
       jsonb_strip_nulls(jsonb_build_object('session_id', b.session_id, 'checkout', b.cd,
         'meter', case when b.electric_delta = 0 and b.water_delta = 0 then 'both' when b.electric_delta = 0 then 'electric' when b.water_delta = 0 then 'water' end,
         'n', case when b.electric_delta <> 0 and b.water_delta = 0 then coalesce(b.water_curr, b.water_prev) else coalesce(b.electric_curr, b.electric_prev) end))
  from base b
 where b.meter_flag is null and b.recorded_at >= p_now - interval '30 days'
   and ((b.electric_delta = 0 and coalesce(b.nights_stayed, 0) > 0) or 'same_as_last' = any (b.meter_notes))
union all
select l.id, 'meter_late_entry', 'yellow',
       jsonb_build_object('session_id', l.session_id, 'checkout', l.cd, 'days', l.nd)
  from late l
 where l.nd > 3 or 'late_entry' = any (l.meter_notes)
union all
select e.id, 'meter_spike', 'yellow',
       jsonb_build_object('session_id', e.session_id, 'checkout', e.cd, 'days', greatest(1, e.cd - e.pcd),
                          'kwh_per_day', round(e.electric_delta / greatest(1, e.cd - e.pcd), 2),
                          'm3_per_day', round(e.water_delta / greatest(1, e.cd - e.pcd), 3))   -- no moving medians here: they change nightly and would reopen an acknowledged finding
  from elig e join med md on md.property_id = e.property_id
 where e.meter_flag is null and e.pcd is not null and e.recorded_at >= p_now - interval '60 days' and md.n >= 3
   and ((md.ke > 0 and e.electric_delta / greatest(1, e.cd - e.pcd) > 3 * md.ke) or (md.kw > 0 and e.water_delta / greatest(1, e.cd - e.pcd) > 3 * md.kw))
$fn$;
revoke all on function public.meter_guard_findings_v1(uuid, timestamptz) from public, anon, authenticated, service_role;
grant execute on function public.meter_guard_findings_v1(uuid, timestamptz) to service_role;

do $$
begin
  if md5(replace((select p.prosrc from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'meter_guard_findings_v1'), E'\r', '')) <> '59440c0c354e3e19a7ce457bebc05b0a' then
    raise exception 'verifier r2 rollback: the restored body is not the live one' using errcode = '55000'; end if;
end $$;

commit;
