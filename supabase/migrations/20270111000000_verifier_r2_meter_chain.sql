-- Verifier Release 2 (plan docs/verifier-fixes-20261217/PLAN-smart-verifier.md 2.5 + Release 2; brief r2-meter-brief.md).
-- Replaces ONLY public.meter_guard_findings_v1 (same signature, same return columns reading_id, kind, severity, details). V23 and meter_chain_v1 are not touched.
--   meter_span_twice (red)   2 or more counted readings whose electric spans overlap (A.prev < B.curr and B.prev < A.curr, both spans longer than 0). One row per group of
--                            overlapping readings (the Aug double save is 1 group of 3). reading_id = lowest id of the group. details: readings (sorted ids), spans [{id, from, to}],
--                            suggest_flag (the one reading whose span equals the union of the others, else null), fp (sorted ids, comma joined).
--   meter_gap_by_flag (yellow)  a chain break at reading E where a NOT counted reading X (misread, under_review, duplicate) of the same property lies between E's predecessor P and E
--                            (read time between P and E AND X ends where E starts, or X.electric_prev within 0.5 of P's electric end, or X.water_prev within 0.01 of P's water end). One row per flagged X (the earliest break it explains).
--                            reading_id = X. details: flagged, flag, next (E), meter (the meters that really break), expected_electric / expected_water (E's prev values), X's own values, fp = X,E.
--   meter_chain_broken (red) only a break with no explanation: not in a span_twice group, not explained by a flagged reading. details keep the old fields and gain fp = predecessor,E.
--   photo date, same number, late entry, spike: unchanged.
-- Guard (55000, nothing changes): the live body must be the one this was cut from (md5 of prosrc with CR stripped) or this release's own body (a second run). Grants restated as live: service_role only.
-- Rollback: supabase/rollbacks/20270111_verifier_r2_meter_chain.sql restores the live body verbatim.
-- No begin/commit: the apply runner wraps the file and the ledger row in one transaction.

do $$
declare v_md5 text;
begin
  select md5(replace(p.prosrc, E'\r', '')) into v_md5
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'public' and p.proname = 'meter_guard_findings_v1';
  if v_md5 is null then raise exception 'verifier r2: public.meter_guard_findings_v1 is missing' using errcode = '55000'; end if;
  if v_md5 not in ('59440c0c354e3e19a7ce457bebc05b0a', '41b6724d96b2a639940e1dc92ae0638f') then
    raise exception 'verifier r2: public.meter_guard_findings_v1 is not the body this release was cut from (md5 %)', v_md5 using errcode = '55000'; end if;
end $$;

create or replace function public.meter_guard_findings_v1(p_property_id uuid default null, p_now timestamptz default now())
returns table (reading_id uuid, kind text, severity text, details jsonb)
language sql
stable
security definer
set search_path to ''
as $fn$
with recursive
base as (
  select m.id, m.session_id, m.property_id, m.recorded_at, m.meter_flag, m.electric_prev, m.electric_curr, m.electric_delta, m.water_prev, m.water_curr, m.water_delta,
         cs.checkout_date, cs.nights_stayed, (m.recorded_at at time zone 'Asia/Manila')::date rec_day,
         m.read_at, m.read_at_source, m.meter_notes,
         (coalesce(m.read_at, m.recorded_at) at time zone 'Asia/Manila')::date read_day,
         coalesce(m.read_at, m.recorded_at) rt,
         coalesce(cs.checkout_date, (coalesce(m.read_at, m.recorded_at) at time zone 'Asia/Manila')::date) cd,
         public.meter_counted_v1(m) counted
    from public.meter_readings m left join public.cleaning_sessions cs on cs.id = m.session_id
   where (p_property_id is null or m.property_id = p_property_id)
),
elig as (
  select b.id, b.session_id, b.property_id, b.recorded_at, b.cd, b.rt, b.meter_flag, b.electric_prev, b.water_prev, b.electric_delta, b.water_delta,
         coalesce(b.electric_curr, b.electric_prev + b.electric_delta) ec,
         coalesce(b.water_curr, b.water_prev + b.water_delta) wc,
         lag(coalesce(b.electric_curr, b.electric_prev + b.electric_delta)) over w pe,
         lag(coalesce(b.water_curr, b.water_prev + b.water_delta)) over w pw,
         lag(b.cd) over w pcd,
         lag(b.id) over w pid,
         lag(b.rt) over w prt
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
),
-- R2: counted readings whose electric spans overlap (both directions), grouped into connected components; comp = the lowest id of the group
edges as (
  select a.id aid, o.id bid
    from elig a join elig o on o.property_id = a.property_id and o.id <> a.id and a.electric_prev < o.ec - 0.5 and o.electric_prev < a.ec - 0.5
   where a.ec > a.electric_prev and o.ec > o.electric_prev
),
reach(root, node) as (
  select distinct aid, aid from edges
  union
  select r.root, e.bid from reach r join edges e on e.aid = r.node
),
grp as (
  select c.comp, e.id, e.electric_prev, e.ec, e.recorded_at
    from (select r.root id, (array_agg(r.node order by r.node))[1] comp from reach r group by r.root) c join elig e on e.id = c.id
),
-- a member X is the single long save when its span equals the union of the others' spans (and those others leave no gap between them)
cand as (
  select x.comp, x.id, x.recorded_at
    from grp x
   cross join lateral (
     select min(oo.electric_prev) mn, max(oo.ec) mx, coalesce(bool_or(oo.gap), false) gap
       from (select o.electric_prev, o.ec,
                    o.electric_prev > max(o.ec) over (order by o.electric_prev, o.ec, o.id rows between unbounded preceding and 1 preceding) gap
               from grp o where o.comp = x.comp and o.id <> x.id) oo) s
   where x.electric_prev = s.mn and x.ec = s.mx and not s.gap
),
twice as (
  select g.comp,
         array_agg(g.id order by g.id) ids,
         jsonb_agg(jsonb_build_object('id', g.id, 'from', g.electric_prev, 'to', g.ec) order by g.electric_prev, g.ec, g.id) spans,
         (select (array_agg(c.id order by c.recorded_at desc, c.id desc))[1] from cand c where c.comp = g.comp) suggest
    from grp g group by g.comp
),
brk as (
  select e.* from elig e
   where e.meter_flag is null and e.pe is not null and (abs(e.electric_prev - e.pe) > 0.5 or abs(e.water_prev - e.pw) > 0.01)
     and not exists (select 1 from grp g where g.id = e.id)
),
-- R2: a flagged (not counted) reading between the predecessor and the reading after the break explains that break
gapx as (
  select distinct on (b.id) b.id eid, x.id xid, x.meter_flag xflag, x.electric_prev xep, coalesce(x.electric_curr, x.electric_prev + x.electric_delta) xec,
         x.water_prev xwp, coalesce(x.water_curr, x.water_prev + x.water_delta) xwc
    from brk b
    join base x on x.property_id = b.property_id and not x.counted and x.meter_flag in ('misread', 'under_review', 'duplicate')
               -- each meter that broke must be bridged by X on that meter: X starts at the predecessor's end, or X (read between the two) ends at E's start
               and (abs(b.electric_prev - b.pe) <= 0.5
                    or abs(x.electric_prev - b.pe) <= 0.5
                    or (x.rt > b.prt and x.rt < b.rt and abs(coalesce(x.electric_curr, x.electric_prev + x.electric_delta) - b.electric_prev) <= 0.5))
               and (abs(b.water_prev - b.pw) <= 0.01
                    or abs(x.water_prev - b.pw) <= 0.01
                    or (x.rt > b.prt and x.rt < b.rt and abs(coalesce(x.water_curr, x.water_prev + x.water_delta) - b.water_prev) <= 0.01))
   order by b.id, (abs(x.electric_prev - b.pe) <= 0.5 or abs(x.water_prev - b.pw) <= 0.01) desc, x.rt desc, x.id
),
-- one finding per flagged reading: the earliest break it explains; any other break it matched stays red below
gx1 as (
  select distinct on (x.xid) x.* from gapx x join brk e on e.id = x.eid order by x.xid, e.rt, e.id
)
select e.id as reading_id, 'meter_chain_broken'::text as kind, 'red'::text as severity,
       jsonb_build_object('session_id', e.session_id, 'checkout', e.cd, 'reading', e.ec, 'prev', e.electric_prev, 'before', e.pe,
                          'water_prev', e.water_prev, 'water_before', e.pw,
                          'meter', case when abs(e.electric_prev - e.pe) > 0.5 and abs(e.water_prev - e.pw) > 0.01 then 'both'
                                        when abs(e.electric_prev - e.pe) > 0.5 then 'electric' else 'water' end,
                          'fp', e.pid::text || ',' || e.id::text) as details
  from brk e
 where not exists (select 1 from gx1 x where x.eid = e.id)
union all
select t.comp, 'meter_span_twice', 'red',
       jsonb_build_object('readings', to_jsonb(t.ids), 'spans', t.spans, 'suggest_flag', t.suggest, 'fp', array_to_string(t.ids, ','))
  from twice t
union all
select x.xid, 'meter_gap_by_flag', 'yellow',
       jsonb_build_object('flagged', x.xid, 'flag', x.xflag, 'next', e.id, 'session_id', e.session_id, 'checkout', e.cd,
                          'meter', case when abs(e.electric_prev - e.pe) > 0.5 and abs(e.water_prev - e.pw) > 0.01 then 'both'
                                        when abs(e.electric_prev - e.pe) > 0.5 then 'electric' else 'water' end,
                          'before', e.pe, 'water_before', e.pw,
                          'expected_electric', e.electric_prev, 'expected_water', e.water_prev,
                          'flagged_electric_prev', x.xep, 'flagged_electric', x.xec, 'flagged_water_prev', x.xwp, 'flagged_water', x.xwc,
                          'fp', x.xid::text || ',' || e.id::text)
  from gx1 x join brk e on e.id = x.eid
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
  if has_function_privilege('anon', 'public.meter_guard_findings_v1(uuid,timestamptz)', 'execute') or has_function_privilege('authenticated', 'public.meter_guard_findings_v1(uuid,timestamptz)', 'execute')
     or not has_function_privilege('service_role', 'public.meter_guard_findings_v1(uuid,timestamptz)', 'execute') then raise exception 'verifier r2: findings function grants are wrong' using errcode = '55000'; end if;
  perform 1 from public.meter_guard_findings_v1();   -- the rules parse and run on the live rows
end $$;
