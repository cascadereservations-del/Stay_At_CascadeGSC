-- Meter guard replay (Lloyd 2026-12-02, lane M1 SQL). READ ONLY: begins a read-only transaction and rolls back. It evaluates the new rules on the live rows WITHOUT the migration
-- applied: the backfill rule (read_at from the meter photo time in drive_files, else checkout 12:00 Manila, else recorded_at) and the findings rules are inlined as CTEs, the same text
-- as supabase/migrations/20261229000000_meter_guard.sql. Writes nothing; nothing is printed that names a guest.
-- Run: cd stay-site; CASCADE_SSH_BIN=/c/Windows/System32/OpenSSH/ssh.exe bash scripts/migrations/run-sql-on-host.sh <abs path of this file>
-- Prints: 1) every finding, 2) counts by kind, 3) monthly counted kWh: live (meter_chain_v1 today), after (the migrated chain), and if every photo-dated row were dated by its photo day,
--         4) how the backfill would date the rows (source counts).
\pset format aligned
\pset border 1
begin transaction read only;

\echo '== 1. findings: reading, kind, severity, details =='
with f as (
with
base as (
  select m.id, m.session_id, m.property_id, m.recorded_at, m.meter_flag, m.electric_prev, m.electric_curr, m.electric_delta, m.water_prev, m.water_curr, m.water_delta,
         cs.checkout_date, cs.nights_stayed, (m.recorded_at at time zone 'Asia/Manila')::date rec_day,
         coalesce(pt.t,
            case when cs.checkout_date is not null and ((cs.checkout_date + time '12:00') at time zone 'Asia/Manila') <= m.recorded_at
                 then ((cs.checkout_date + time '12:00') at time zone 'Asia/Manila') end,
            m.recorded_at) read_at, case when pt.t is not null then 'photo_file'
              when cs.checkout_date is not null and ((cs.checkout_date + time '12:00') at time zone 'Asia/Manila') <= m.recorded_at then 'checkout'
              else 'typed' end read_at_source, '{}'::text[] meter_notes,
         (coalesce(pt.t,
            case when cs.checkout_date is not null and ((cs.checkout_date + time '12:00') at time zone 'Asia/Manila') <= m.recorded_at
                 then ((cs.checkout_date + time '12:00') at time zone 'Asia/Manila') end,
            m.recorded_at) at time zone 'Asia/Manila')::date read_day,
         coalesce(cs.checkout_date, (coalesce(pt.t,
            case when cs.checkout_date is not null and ((cs.checkout_date + time '12:00') at time zone 'Asia/Manila') <= m.recorded_at
                 then ((cs.checkout_date + time '12:00') at time zone 'Asia/Manila') end,
            m.recorded_at) at time zone 'Asia/Manila')::date) cd,
         (m.meter_flag is null or m.meter_flag in ('typed_accepted', 'estimated')) counted
    from public.meter_readings m left join public.cleaning_sessions cs on cs.id = m.session_id
    left join lateral (
          select min(q.t) t
            from (select case when pg_input_is_valid(x->>'taken_at', 'timestamptz') then (x->>'taken_at')::timestamptz end t
                    from jsonb_array_elements(case when jsonb_typeof(cs.drive_files) = 'array' then cs.drive_files else '[]'::jsonb end) x
                   where jsonb_typeof(x) = 'object' and (x->>'section') ilike '%meter%') q
           where q.t is not null and q.t <= m.recorded_at + interval '1 minute') pt on true
   where (null::uuid is null or m.property_id = null::uuid)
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
   where e.pcd is not null and e.recorded_at >= now() - interval '60 days'
   group by e.property_id
),
late as (
  select b.*, (b.rec_day - coalesce(b.checkout_date, b.read_day)) nd,
         exists (select 1 from base o
                  where o.property_id = b.property_id and o.id <> b.id and o.counted and o.session_id is distinct from b.session_id
                    and abs(extract(epoch from o.recorded_at - b.recorded_at)) <= 900) bt
    from base b
   where b.meter_flag is null and b.recorded_at >= now() - interval '30 days'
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
 where b.meter_flag is null and b.recorded_at >= now() - interval '30 days'
   and ((b.checkout_date is not null and b.read_at_source in ('photo_exif', 'photo_file') and b.read_day not in (b.checkout_date, b.checkout_date + 1))
        or 'photo_time_off' = any (b.meter_notes))
union all
select b.id, 'meter_same_number', 'yellow',
       jsonb_build_object('session_id', b.session_id, 'checkout', b.cd, 'n', coalesce(b.electric_curr, b.electric_prev))
  from base b
 where b.meter_flag is null and b.recorded_at >= now() - interval '30 days'
   and ((b.electric_delta = 0 and coalesce(b.nights_stayed, 0) > 0) or 'same_as_last' = any (b.meter_notes))
union all
select l.id, 'meter_late_entry', 'yellow',
       jsonb_build_object('session_id', l.session_id, 'checkout', l.cd, 'days', l.nd, 'batched', (l.nd <= 3 and l.bt))
  from late l
 where l.nd > 3 or (l.nd >= 1 and l.bt) or 'late_entry' = any (l.meter_notes)
union all
select e.id, 'meter_spike', 'yellow',
       jsonb_build_object('session_id', e.session_id, 'checkout', e.cd, 'days', greatest(1, e.cd - e.pcd),
                          'kwh_per_day', round(e.electric_delta / greatest(1, e.cd - e.pcd), 2), 'median_kwh', round(md.ke::numeric, 2),
                          'm3_per_day', round(e.water_delta / greatest(1, e.cd - e.pcd), 3), 'median_m3', round(md.kw::numeric, 3))
  from elig e join med md on md.property_id = e.property_id
 where e.meter_flag is null and e.pcd is not null and e.recorded_at >= now() - interval '60 days' and md.n >= 3
   and ((md.ke > 0 and e.electric_delta / greatest(1, e.cd - e.pcd) > 3 * md.ke) or (md.kw > 0 and e.water_delta / greatest(1, e.cd - e.pcd) > 3 * md.kw))
)
select left(f.reading_id::text, 8) as reading, f.kind, f.severity, f.details::text as details from f order by f.kind, f.reading_id;;

\echo '== 2. findings by kind =='
with f as (
with
base as (
  select m.id, m.session_id, m.property_id, m.recorded_at, m.meter_flag, m.electric_prev, m.electric_curr, m.electric_delta, m.water_prev, m.water_curr, m.water_delta,
         cs.checkout_date, cs.nights_stayed, (m.recorded_at at time zone 'Asia/Manila')::date rec_day,
         coalesce(pt.t,
            case when cs.checkout_date is not null and ((cs.checkout_date + time '12:00') at time zone 'Asia/Manila') <= m.recorded_at
                 then ((cs.checkout_date + time '12:00') at time zone 'Asia/Manila') end,
            m.recorded_at) read_at, case when pt.t is not null then 'photo_file'
              when cs.checkout_date is not null and ((cs.checkout_date + time '12:00') at time zone 'Asia/Manila') <= m.recorded_at then 'checkout'
              else 'typed' end read_at_source, '{}'::text[] meter_notes,
         (coalesce(pt.t,
            case when cs.checkout_date is not null and ((cs.checkout_date + time '12:00') at time zone 'Asia/Manila') <= m.recorded_at
                 then ((cs.checkout_date + time '12:00') at time zone 'Asia/Manila') end,
            m.recorded_at) at time zone 'Asia/Manila')::date read_day,
         coalesce(cs.checkout_date, (coalesce(pt.t,
            case when cs.checkout_date is not null and ((cs.checkout_date + time '12:00') at time zone 'Asia/Manila') <= m.recorded_at
                 then ((cs.checkout_date + time '12:00') at time zone 'Asia/Manila') end,
            m.recorded_at) at time zone 'Asia/Manila')::date) cd,
         (m.meter_flag is null or m.meter_flag in ('typed_accepted', 'estimated')) counted
    from public.meter_readings m left join public.cleaning_sessions cs on cs.id = m.session_id
    left join lateral (
          select min(q.t) t
            from (select case when pg_input_is_valid(x->>'taken_at', 'timestamptz') then (x->>'taken_at')::timestamptz end t
                    from jsonb_array_elements(case when jsonb_typeof(cs.drive_files) = 'array' then cs.drive_files else '[]'::jsonb end) x
                   where jsonb_typeof(x) = 'object' and (x->>'section') ilike '%meter%') q
           where q.t is not null and q.t <= m.recorded_at + interval '1 minute') pt on true
   where (null::uuid is null or m.property_id = null::uuid)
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
   where e.pcd is not null and e.recorded_at >= now() - interval '60 days'
   group by e.property_id
),
late as (
  select b.*, (b.rec_day - coalesce(b.checkout_date, b.read_day)) nd,
         exists (select 1 from base o
                  where o.property_id = b.property_id and o.id <> b.id and o.counted and o.session_id is distinct from b.session_id
                    and abs(extract(epoch from o.recorded_at - b.recorded_at)) <= 900) bt
    from base b
   where b.meter_flag is null and b.recorded_at >= now() - interval '30 days'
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
 where b.meter_flag is null and b.recorded_at >= now() - interval '30 days'
   and ((b.checkout_date is not null and b.read_at_source in ('photo_exif', 'photo_file') and b.read_day not in (b.checkout_date, b.checkout_date + 1))
        or 'photo_time_off' = any (b.meter_notes))
union all
select b.id, 'meter_same_number', 'yellow',
       jsonb_build_object('session_id', b.session_id, 'checkout', b.cd, 'n', coalesce(b.electric_curr, b.electric_prev))
  from base b
 where b.meter_flag is null and b.recorded_at >= now() - interval '30 days'
   and ((b.electric_delta = 0 and coalesce(b.nights_stayed, 0) > 0) or 'same_as_last' = any (b.meter_notes))
union all
select l.id, 'meter_late_entry', 'yellow',
       jsonb_build_object('session_id', l.session_id, 'checkout', l.cd, 'days', l.nd, 'batched', (l.nd <= 3 and l.bt))
  from late l
 where l.nd > 3 or (l.nd >= 1 and l.bt) or 'late_entry' = any (l.meter_notes)
union all
select e.id, 'meter_spike', 'yellow',
       jsonb_build_object('session_id', e.session_id, 'checkout', e.cd, 'days', greatest(1, e.cd - e.pcd),
                          'kwh_per_day', round(e.electric_delta / greatest(1, e.cd - e.pcd), 2), 'median_kwh', round(md.ke::numeric, 2),
                          'm3_per_day', round(e.water_delta / greatest(1, e.cd - e.pcd), 3), 'median_m3', round(md.kw::numeric, 3))
  from elig e join med md on md.property_id = e.property_id
 where e.meter_flag is null and e.pcd is not null and e.recorded_at >= now() - interval '60 days' and md.n >= 3
   and ((md.ke > 0 and e.electric_delta / greatest(1, e.cd - e.pcd) > 3 * md.ke) or (md.kw > 0 and e.water_delta / greatest(1, e.cd - e.pcd) > 3 * md.kw))
)
select f.kind, f.severity, count(*) n from f group by 1, 2 order by 1;;

\echo '== 3. monthly counted kWh (rows the KPI chain keeps): live | after migration | if photo-dated =='
with
base as (
  select m.id, m.session_id, m.property_id, m.recorded_at, m.meter_flag, m.electric_prev, m.electric_curr, m.electric_delta, m.water_prev, m.water_curr, m.water_delta,
         cs.checkout_date, cs.nights_stayed, (m.recorded_at at time zone 'Asia/Manila')::date rec_day,
         coalesce(pt.t,
            case when cs.checkout_date is not null and ((cs.checkout_date + time '12:00') at time zone 'Asia/Manila') <= m.recorded_at
                 then ((cs.checkout_date + time '12:00') at time zone 'Asia/Manila') end,
            m.recorded_at) read_at, case when pt.t is not null then 'photo_file'
              when cs.checkout_date is not null and ((cs.checkout_date + time '12:00') at time zone 'Asia/Manila') <= m.recorded_at then 'checkout'
              else 'typed' end read_at_source, '{}'::text[] meter_notes,
         (coalesce(pt.t,
            case when cs.checkout_date is not null and ((cs.checkout_date + time '12:00') at time zone 'Asia/Manila') <= m.recorded_at
                 then ((cs.checkout_date + time '12:00') at time zone 'Asia/Manila') end,
            m.recorded_at) at time zone 'Asia/Manila')::date read_day,
         coalesce(cs.checkout_date, (coalesce(pt.t,
            case when cs.checkout_date is not null and ((cs.checkout_date + time '12:00') at time zone 'Asia/Manila') <= m.recorded_at
                 then ((cs.checkout_date + time '12:00') at time zone 'Asia/Manila') end,
            m.recorded_at) at time zone 'Asia/Manila')::date) cd,
         (m.meter_flag is null or m.meter_flag in ('typed_accepted', 'estimated')) counted
    from public.meter_readings m left join public.cleaning_sessions cs on cs.id = m.session_id
    left join lateral (
          select min(q.t) t
            from (select case when pg_input_is_valid(x->>'taken_at', 'timestamptz') then (x->>'taken_at')::timestamptz end t
                    from jsonb_array_elements(case when jsonb_typeof(cs.drive_files) = 'array' then cs.drive_files else '[]'::jsonb end) x
                   where jsonb_typeof(x) = 'object' and (x->>'section') ilike '%meter%') q
           where q.t is not null and q.t <= m.recorded_at + interval '1 minute') pt on true
   where (null::uuid is null or m.property_id = null::uuid)
),
chain_after as (
  select b.id, b.electric_delta, b.cd, b.read_day, b.read_at_source,
         lag(coalesce(b.electric_curr, b.electric_prev + b.electric_delta)) over w pc, b.electric_prev
    from base b
   where b.counted and b.electric_prev > 0 and b.water_prev > 0 and b.electric_delta >= 0 and b.water_delta >= 0
  window w as (partition by b.property_id order by b.electric_prev, b.cd, b.recorded_at, b.id)
), live as (
  select date_trunc('month', c.cd)::date mth, sum(c.electric_delta) kwh, count(*) n
    from (select distinct property_id from public.meter_readings where property_id is not null) p
    cross join lateral public.meter_chain_v1(p.property_id) c where c.chain_ok group by 1
), aft as (
  select date_trunc('month', c.cd)::date mth, sum(c.electric_delta) kwh, count(*) n from chain_after c where c.pc is null or c.electric_prev = c.pc group by 1
), alt as (
  select date_trunc('month', case when c.read_at_source in ('photo_exif', 'photo_file') then c.read_day else c.cd end)::date mth, sum(c.electric_delta) kwh, count(*) n
    from chain_after c where c.pc is null or c.electric_prev = c.pc group by 1
)
select to_char(m.mth, 'YYYY-MM') as month, l.kwh live_kwh, l.n live_n, a.kwh after_kwh, a.n after_n, t.kwh photo_dated_kwh, t.n photo_dated_n
  from (select mth from live union select mth from aft union select mth from alt) m
  left join live l on l.mth = m.mth left join aft a on a.mth = m.mth left join alt t on t.mth = m.mth
 order by m.mth;

\echo '== 4. backfill read_at_source counts and reading dates that differ from the checkout day =='
with
base as (
  select m.id, m.session_id, m.property_id, m.recorded_at, m.meter_flag, m.electric_prev, m.electric_curr, m.electric_delta, m.water_prev, m.water_curr, m.water_delta,
         cs.checkout_date, cs.nights_stayed, (m.recorded_at at time zone 'Asia/Manila')::date rec_day,
         coalesce(pt.t,
            case when cs.checkout_date is not null and ((cs.checkout_date + time '12:00') at time zone 'Asia/Manila') <= m.recorded_at
                 then ((cs.checkout_date + time '12:00') at time zone 'Asia/Manila') end,
            m.recorded_at) read_at, case when pt.t is not null then 'photo_file'
              when cs.checkout_date is not null and ((cs.checkout_date + time '12:00') at time zone 'Asia/Manila') <= m.recorded_at then 'checkout'
              else 'typed' end read_at_source, '{}'::text[] meter_notes,
         (coalesce(pt.t,
            case when cs.checkout_date is not null and ((cs.checkout_date + time '12:00') at time zone 'Asia/Manila') <= m.recorded_at
                 then ((cs.checkout_date + time '12:00') at time zone 'Asia/Manila') end,
            m.recorded_at) at time zone 'Asia/Manila')::date read_day,
         coalesce(cs.checkout_date, (coalesce(pt.t,
            case when cs.checkout_date is not null and ((cs.checkout_date + time '12:00') at time zone 'Asia/Manila') <= m.recorded_at
                 then ((cs.checkout_date + time '12:00') at time zone 'Asia/Manila') end,
            m.recorded_at) at time zone 'Asia/Manila')::date) cd,
         (m.meter_flag is null or m.meter_flag in ('typed_accepted', 'estimated')) counted
    from public.meter_readings m left join public.cleaning_sessions cs on cs.id = m.session_id
    left join lateral (
          select min(q.t) t
            from (select case when pg_input_is_valid(x->>'taken_at', 'timestamptz') then (x->>'taken_at')::timestamptz end t
                    from jsonb_array_elements(case when jsonb_typeof(cs.drive_files) = 'array' then cs.drive_files else '[]'::jsonb end) x
                   where jsonb_typeof(x) = 'object' and (x->>'section') ilike '%meter%') q
           where q.t is not null and q.t <= m.recorded_at + interval '1 minute') pt on true
   where (null::uuid is null or m.property_id = null::uuid)
)
select b.read_at_source, count(*) n, count(*) filter (where b.checkout_date is not null and b.read_day <> b.checkout_date) read_day_differs_from_checkout from base b group by 1 order by 1;

rollback;
