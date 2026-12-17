-- Verifier Release 2 (docs/verifier-fixes-20261217/r2-meter-brief.md): meter_guard_findings_v1 knows double saves and flagged gaps.
-- Every case is one bad row set on its OWN synthetic property and every call is scoped to it, so the answers are the same on the row-less CI database and on a restored production copy.
begin;
select plan(25);

insert into auth.users(id) values ('d8200000-0000-4000-8000-000000000001') on conflict(id) do nothing;
insert into public.properties(id, name, is_active)
select ('d8100000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid, 'Synthetic Verifier R2 ' || n, true from generate_series(1, 11) n;

create function pg_temp.pid(p int) returns uuid language sql as $$ select ('d8100000-0000-4000-8000-' || lpad(p::text, 12, '0'))::uuid $$;
create function pg_temp.mk(p int, n int, co date, nights int, ep numeric, ec numeric, wp numeric, wc numeric, rec timestamptz, flag text default null) returns void
language plpgsql as $f$
declare sid uuid := ('d8300000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid;
        rid uuid := ('d8400000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid;
begin
  insert into public.cleaning_sessions(id, submission_id, cleaner_name, property_id, submitted_by_user_id, checkout_date, nights_stayed)
  values (sid, 'vr2-test-' || n, 'Synthetic Cleaner', pg_temp.pid(p), 'd8200000-0000-4000-8000-000000000001', co, nights);
  insert into public.meter_readings(id, session_id, property_id, submitted_by_user_id, electric_prev, electric_curr, electric_delta, water_prev, water_curr, water_delta,
                                    recorded_at, read_at, read_at_source, meter_flag)
  values (rid, sid, pg_temp.pid(p), 'd8200000-0000-4000-8000-000000000001', ep, ec, ec - ep, wp, wc, wc - wp, rec, ((co + time '12:00') at time zone 'Asia/Manila'), 'checkout', flag);
end $f$;
create function pg_temp.rid(n int) returns uuid language sql as $$ select ('d8400000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid $$;
create function pg_temp.mg(p int) returns text language sql as $$
  select coalesce(string_agg(right(reading_id::text, 3) || ':' || kind || '/' || severity, ',' order by reading_id, kind), '')
    from public.meter_guard_findings_v1(pg_temp.pid(p), '2026-12-02 00:00+00') $$;
create function pg_temp.dt(p int, k text) returns jsonb language sql as $$
  select details from public.meter_guard_findings_v1(pg_temp.pid(p), '2026-12-02 00:00+00') where kind = k $$;

-- 1. The Aug shape: 3522->3549 saved again as 3522->3536 + 3536->3549. One cause, ONE finding, and no chain_broken for any of the three.
select pg_temp.mk(1, 301, '2026-11-08', 2, 3522, 3536, 100, 105, '2026-11-09 06:00+00');
select pg_temp.mk(1, 302, '2026-11-09', 2, 3522, 3549, 100, 110, '2026-11-11 06:00+00');
select pg_temp.mk(1, 303, '2026-11-09', 2, 3536, 3549, 105, 110, '2026-11-10 06:00+00');
select is(pg_temp.mg(1), '301:meter_span_twice/red', 'Aug shape: one red meter_span_twice, keyed by the lowest id, and no chain_broken');
select is(pg_temp.dt(1, 'meter_span_twice') ->> 'suggest_flag', pg_temp.rid(302)::text, 'Aug shape: the long save 3522->3549 is the one to flag');
select is(pg_temp.dt(1, 'meter_span_twice') ->> 'fp', pg_temp.rid(301) || ',' || pg_temp.rid(302) || ',' || pg_temp.rid(303), 'Aug shape: the fingerprint is the sorted ids');
select is(jsonb_array_length(pg_temp.dt(1, 'meter_span_twice') -> 'readings')::text || '/' || trim_scale((pg_temp.dt(1, 'meter_span_twice') -> 'spans' -> 0 ->> 'from')::numeric)::text || '>' || trim_scale((pg_temp.dt(1, 'meter_span_twice') -> 'spans' -> 2 ->> 'to')::numeric)::text,
  '3/3522>3549', 'Aug shape: three readings and their spans are listed');
update public.meter_readings set meter_flag = 'duplicate' where id = pg_temp.rid(302);
select is(pg_temp.mg(1), '', 'Aug shape: flagging the long save as duplicate leaves a clean chain and closes the finding');

-- 2. The Mar shape: a misread reading between two counted ones. The break is explained by the flagged reading, yellow, no chain_broken.
select pg_temp.mk(2, 401, '2026-11-10', 2, 1760, 1780, 50, 51, '2026-11-10 06:00+00');
select pg_temp.mk(2, 402, '2026-11-12', 2, 1780, 1793, 51, 53, '2026-11-12 06:00+00', 'misread');
select pg_temp.mk(2, 403, '2026-11-14', 2, 1793, 1810, 51, 52, '2026-11-14 06:00+00');
select is(pg_temp.mg(2), '402:meter_gap_by_flag/yellow', 'Mar shape: one yellow meter_gap_by_flag on the flagged reading, no chain_broken');
select is((select (d ->> 'next') || '/' || (d ->> 'flag') || '/' || (d ->> 'meter') || '/' || trim_scale((d ->> 'expected_electric')::numeric)::text || '/' || trim_scale((d ->> 'expected_water')::numeric)::text
                  || '/' || (d ->> 'flagged') from (select pg_temp.dt(2, 'meter_gap_by_flag') d) s),
  pg_temp.rid(403) || '/misread/electric/1793/51/' || pg_temp.rid(402), 'Mar shape: names the next reading, the flag, the electric meter and the value to correct to');
select is(pg_temp.dt(2, 'meter_gap_by_flag') ->> 'fp', pg_temp.rid(402) || ',' || pg_temp.rid(403), 'Mar shape: the fingerprint is the flagged reading and the next one');

-- 3. A water digit misread: electric holds, so only water is named.
select pg_temp.mk(3, 501, '2026-11-10', 2, 2000, 2010, 10, 11, '2026-11-10 06:00+00');
select pg_temp.mk(3, 502, '2026-11-12', 2, 2010, 2010, 11, 12.4, '2026-11-12 06:00+00', 'under_review');
select pg_temp.mk(3, 503, '2026-11-14', 2, 2010, 2020, 12.4, 13, '2026-11-14 06:00+00');
select is(pg_temp.mg(3) || '/' || (pg_temp.dt(3, 'meter_gap_by_flag') ->> 'meter') || '/' || trim_scale((pg_temp.dt(3, 'meter_gap_by_flag') ->> 'expected_water')::numeric)::text,
  '502:meter_gap_by_flag/yellow/water/12.4', 'water digit: gap_by_flag names water only and the value to correct to');

-- 4. A real unexplained break: a flagged reading far away in time and value explains nothing, so chain_broken stays, with a fingerprint.
select pg_temp.mk(4, 601, '2026-10-01', 2, 50, 60, 5, 6, '2026-10-01 06:00+00', 'duplicate');
select pg_temp.mk(4, 602, '2026-11-10', 2, 1000, 1050, 100, 105, '2026-11-10 06:00+00');
select pg_temp.mk(4, 603, '2026-11-12', 2, 1050, 1100, 105, 110, '2026-11-12 06:00+00');
select pg_temp.mk(4, 604, '2026-11-14', 2, 1130, 1180, 110, 115, '2026-11-14 06:00+00');
select is(pg_temp.mg(4), '604:meter_chain_broken/red', 'real break: one red chain_broken, the unrelated flagged reading does not explain it');
select is((select (d ->> 'fp') || '/' || trim_scale((d ->> 'prev')::numeric)::text || '>' || trim_scale((d ->> 'before')::numeric)::text || '>' || (d ->> 'meter')
            from (select pg_temp.dt(4, 'meter_chain_broken') d) s),
  pg_temp.rid(603) || ',' || pg_temp.rid(604) || '/1130>1100>electric', 'real break: fp is the reading before and the broken one; the old fields stay');

-- 5. A clean chain finds nothing.
select pg_temp.mk(5, 701, '2026-11-10', 2, 1000, 1010, 100, 101, '2026-11-10 06:00+00');
select pg_temp.mk(5, 702, '2026-11-12', 2, 1010, 1020, 101, 102, '2026-11-12 06:00+00');
select pg_temp.mk(5, 703, '2026-11-14', 2, 1020, 1030, 102, 103, '2026-11-14 06:00+00');
select is(pg_temp.mg(5), '', 'clean chain: nothing');

-- 6. The same span entered twice (equal spans): one finding, the later entry is the one to flag.
select pg_temp.mk(6, 801, '2026-11-10', 2, 4000, 4010, 40, 41, '2026-11-10 06:00+00');
select pg_temp.mk(6, 802, '2026-11-10', 2, 4000, 4010, 40, 41, '2026-11-11 06:00+00');
select pg_temp.mk(6, 803, '2026-11-12', 2, 4010, 4020, 41, 42, '2026-11-12 06:00+00');
select is(pg_temp.mg(6), '801:meter_span_twice/red', 'equal spans: one finding, the next reading is not broken');
select is(pg_temp.dt(6, 'meter_span_twice') ->> 'suggest_flag', pg_temp.rid(802)::text, 'equal spans: the later entry is the one to flag');

-- 7. Two separate double saves give two findings, one each, keyed by the lowest id of each group.
select pg_temp.mk(7, 901, '2026-11-10', 2, 5000, 5010, 50, 51, '2026-11-10 06:00+00');
select pg_temp.mk(7, 902, '2026-11-10', 2, 5000, 5010, 50, 51, '2026-11-11 06:00+00');
select pg_temp.mk(7, 903, '2026-11-12', 2, 5010, 5020, 51, 52, '2026-11-12 06:00+00');
select pg_temp.mk(7, 904, '2026-11-12', 2, 5010, 5020, 51, 52, '2026-11-13 06:00+00');
select is(pg_temp.mg(7), '901:meter_span_twice/red,903:meter_span_twice/red', 'two double saves: two findings, no chain_broken');

-- 8. The fix is a flag: flagging the long reading duplicate in case 1 left the chain in the KPI intact (V23 untouched).
select is((select count(*) from public.meter_chain_v1(pg_temp.pid(1)) where not chain_ok), 0::bigint, 'after the flag the KPI chain of the Aug shape is whole');

-- 8b. A stale copy of an old reading (500->510, flagged duplicate) entered between P and E explains nothing: the 200 kWh gap stays a red chain_broken.
select pg_temp.mk(8, 1011, '2026-11-10', 2, 1000, 1100, 100, 110, '2026-11-10 06:00+00');
select pg_temp.mk(8, 1012, '2026-11-11', 2, 500, 510, 50, 51, '2026-11-11 06:00+00', 'duplicate');
select pg_temp.mk(8, 1013, '2026-11-12', 2, 1300, 1350, 110, 115, '2026-11-12 06:00+00');
select is(pg_temp.mg(8), '013:meter_chain_broken/red', 'stale flagged copy: the gap stays red chain_broken, no gap_by_flag');

-- 9. An overlap smaller than the chain tolerance (0.3 kWh) is no break and no span_twice.
select pg_temp.mk(9, 1021, '2026-11-10', 2, 1000, 1100, 100, 110, '2026-11-10 06:00+00');
select pg_temp.mk(9, 1022, '2026-11-12', 2, 1099.7, 1150, 110, 115, '2026-11-12 06:00+00');
select is(pg_temp.mg(9), '', 'overlap of 0.3 kWh is inside the chain tolerance: nothing');

-- 10. A flagged reading explains a break only on the meter that broke (here water is flat, so it cannot explain the second electric break).
select pg_temp.mk(10, 1031, '2026-11-10', 2, 1000, 1100, 100, 110, '2026-11-10 06:00+00');
select pg_temp.mk(10, 1032, '2026-11-11', 2, 1100, 1130, 110, 110, '2026-11-11 06:00+00', 'misread');
select pg_temp.mk(10, 1033, '2026-11-12', 2, 1150, 1200, 110, 110, '2026-11-12 06:00+00');
select pg_temp.mk(10, 1034, '2026-11-14', 2, 1250, 1300, 110, 111, '2026-11-14 06:00+00');
select is(pg_temp.mg(10), '032:meter_gap_by_flag/yellow,034:meter_chain_broken/red', 'a flag that matches only on the unbroken meter does not hide a later electric break');
select is(pg_temp.dt(10, 'meter_gap_by_flag') ->> 'next', pg_temp.rid(1033)::text, 'the flag explains only the first break');

-- 10b. One flagged reading that truly explains two breaks: ONE yellow (the earliest), the other break stays red.
select pg_temp.mk(11, 1041, '2026-11-10', 2, 1000, 1100, 100, 110, '2026-11-10 06:00+00');
select pg_temp.mk(11, 1042, '2026-11-11', 1, 1150, 1200, 110, 110, '2026-11-11 06:00+00');
select pg_temp.mk(11, 1043, '2026-11-12', 1, 1100, 1150, 110, 120, '2026-11-12 06:00+00', 'misread');
select pg_temp.mk(11, 1044, '2026-11-13', 1, 1200, 1210, 120, 121, '2026-11-13 06:00+00');
select is(pg_temp.mg(11), '043:meter_gap_by_flag/yellow,044:meter_chain_broken/red', 'one flag, two breaks: one yellow, the second break stays red');
select is(pg_temp.dt(11, 'meter_gap_by_flag') ->> 'next', pg_temp.rid(1042)::text, 'one flag, two breaks: next is the earliest break');

-- 11. Grants stay service_role only.
select ok(not has_function_privilege('anon', 'public.meter_guard_findings_v1(uuid,timestamptz)', 'execute'), 'anon cannot run the findings');
select ok(not has_function_privilege('authenticated', 'public.meter_guard_findings_v1(uuid,timestamptz)', 'execute'), 'authenticated cannot run the findings');
select ok(has_function_privilege('service_role', 'public.meter_guard_findings_v1(uuid,timestamptz)', 'execute'), 'service_role can run the findings');

select * from finish();
rollback;
