begin;
select plan(33);

-- Meter guard (D-354 / D-355 / D-461): helper rule, columns, constraints, grants and the five finding kinds.
-- Every expectation is worked by hand from the fixture below; p_now is fixed so the 30 and 60 day windows never drift.

select has_function('public','meter_counted_v1',array['meter_readings'],'meter_counted_v1 exists');
select has_function('public','meter_guard_findings_v1',array['uuid','timestamp with time zone'],'meter_guard_findings_v1 exists');
select has_column('public','meter_readings','read_at','read_at exists');
select has_column('public','meter_readings','read_at_source','read_at_source exists');
select has_column('public','meter_readings','prev_reading_id','prev_reading_id exists');
select has_column('public','meter_readings','meter_notes','meter_notes exists');

-- Fixture helper: one session and one reading. Deltas are plain columns, so the helper writes them the way submit-cleaning does.
insert into auth.users(id) values ('c2000000-0000-4000-8000-000000000001') on conflict(id) do nothing;
insert into public.properties(id,name,is_active)
select ('c1000000-0000-4000-8000-00000000000' || n)::uuid, 'Synthetic Meter Guard ' || n, true from generate_series(1,8) n;

create function pg_temp.mk(p int, n int, co date, nights int, ep numeric, ec numeric, wp numeric, wc numeric,
                           rec timestamptz, rd timestamptz, src text, flag text default null, notes text[] default '{}') returns void
language plpgsql as $f$
declare pid uuid := ('c1000000-0000-4000-8000-00000000000' || p)::uuid;
        sid uuid := ('c3000000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid;
        rid uuid := ('c4000000-0000-4000-8000-' || lpad(n::text,12,'0'))::uuid;
begin
  insert into public.cleaning_sessions(id,submission_id,cleaner_name,property_id,submitted_by_user_id,checkout_date,nights_stayed)
  values (sid,'mg-test-' || n,'Synthetic Cleaner',pid,'c2000000-0000-4000-8000-000000000001',co,nights);
  insert into public.meter_readings(id,session_id,property_id,submitted_by_user_id,electric_prev,electric_curr,electric_delta,water_prev,water_curr,water_delta,
                                    recorded_at,read_at,read_at_source,meter_flag,meter_notes)
  values (rid,sid,pid,'c2000000-0000-4000-8000-000000000001',ep,ec,ec-ep,wp,wc,wc-wp,rec,
          case when src = 'checkout' then ((co + time '12:00') at time zone 'Asia/Manila') else rd end, src, flag, notes);
end $f$;

-- Property 1: five steady readings (10 kWh per 2 days = 5 per day) then a spike (200 kWh in 1 day), then a flagged misread that must not count.
select pg_temp.mk(1, 101, '2026-11-10', 2, 1000, 1010, 100.0, 100.5, '2026-11-10 06:00+00', null, 'checkout');
select pg_temp.mk(1, 102, '2026-11-12', 2, 1010, 1020, 100.5, 101.0, '2026-11-12 06:00+00', null, 'checkout');
select pg_temp.mk(1, 103, '2026-11-14', 2, 1020, 1030, 101.0, 101.5, '2026-11-14 06:00+00', null, 'checkout');
select pg_temp.mk(1, 104, '2026-11-16', 2, 1030, 1040, 101.5, 102.0, '2026-11-16 06:00+00', null, 'checkout');
select pg_temp.mk(1, 105, '2026-11-18', 2, 1040, 1050, 102.0, 102.5, '2026-11-18 06:00+00', null, 'checkout');
select pg_temp.mk(1, 106, '2026-11-19', 1, 1050, 1250, 102.5, 103.0, '2026-11-19 06:00+00', null, 'checkout');
select pg_temp.mk(1, 107, '2026-11-20', 1, 1250, 9000, 103.0, 103.5, '2026-11-20 06:00+00', null, 'checkout', 'misread');

select is(public.meter_counted_v1((select m from public.meter_readings m where id = 'c4000000-0000-4000-8000-000000000101')), true, 'no flag counts');
select is(public.meter_counted_v1((select m from public.meter_readings m where id = 'c4000000-0000-4000-8000-000000000107')), false, 'a misread does not count');

select is((select count(*) from public.meter_guard_findings_v1('c1000000-0000-4000-8000-000000000001','2026-12-02 00:00+00')), 1::bigint,
  'property 1: exactly one finding, so the misread row did not set the median or raise anything');
select is((select reading_id from public.meter_guard_findings_v1('c1000000-0000-4000-8000-000000000001','2026-12-02 00:00+00')), 'c4000000-0000-4000-8000-000000000106'::uuid, 'the spike is the 200 kWh row');
select is((select kind || '/' || severity from public.meter_guard_findings_v1('c1000000-0000-4000-8000-000000000001','2026-12-02 00:00+00')), 'meter_spike/yellow', 'spike is yellow');
select is((select details ? 'median_kwh' or details ? 'median_m3' from public.meter_guard_findings_v1('c1000000-0000-4000-8000-000000000001','2026-12-02 00:00+00')), false, 'the spike detail carries no moving median (it would reopen an acknowledged finding every night)');
select is((select details->>'kwh_per_day' from public.meter_guard_findings_v1('c1000000-0000-4000-8000-000000000001','2026-12-02 00:00+00')), '200.00', 'the spike detail keeps the row''s own per-day use');

-- Property 2: the third reading starts at 1130 but the one before ended at 1100 (electric chain broken; water chain holds: 110 and 110).
select pg_temp.mk(2, 201, '2026-11-10', 2, 1000, 1050, 100, 105, '2026-11-10 06:00+00', null, 'checkout');
select pg_temp.mk(2, 202, '2026-11-12', 2, 1050, 1100, 105, 110, '2026-11-12 06:00+00', null, 'checkout');
select pg_temp.mk(2, 203, '2026-11-14', 2, 1130, 1180, 110, 115, '2026-11-14 06:00+00', null, 'checkout');
select is((select count(*) from public.meter_guard_findings_v1('c1000000-0000-4000-8000-000000000002','2026-12-02 00:00+00')), 1::bigint, 'property 2: one finding');
select is((select kind || '/' || severity || '/' || reading_id from public.meter_guard_findings_v1('c1000000-0000-4000-8000-000000000002','2026-12-02 00:00+00')),
  'meter_chain_broken/red/c4000000-0000-4000-8000-000000000203', 'the broken link is the third reading, red');
select is((select trim_scale((details->>'prev')::numeric)::text || '>' || trim_scale((details->>'before')::numeric)::text || '>' || (details->>'meter') from public.meter_guard_findings_v1('c1000000-0000-4000-8000-000000000002','2026-12-02 00:00+00')),
  '1130>1100>electric', 'starts at 1130, the reading before ended at 1100, electric only');

-- Property 3: checkout 20 Nov, photo file time 17 Nov 12:00 Manila: before checkout-1 (19 Nov), so off. (D-462: checkout-1 .. checkout+3 is normal.)
select pg_temp.mk(3, 301, '2026-11-20', 2, 500, 520, 50, 51, '2026-11-20 06:00+00', '2026-11-17 04:00+00', 'photo_file');
select is((select kind || '/' || severity from public.meter_guard_findings_v1('c1000000-0000-4000-8000-000000000003','2026-12-02 00:00+00')), 'meter_photo_date/yellow', 'a photo three days before checkout is flagged');
select is((select details->>'taken' from public.meter_guard_findings_v1('c1000000-0000-4000-8000-000000000003','2026-12-02 00:00+00')), '2026-11-17', 'the taken day is the Manila day');

-- Property 4: the electric number did not move across a three night stay.
select pg_temp.mk(4, 401, '2026-11-20', 3, 600, 600, 50, 51, '2026-11-20 06:00+00', null, 'checkout');
select is((select kind || '/' || trim_scale((details->>'n')::numeric)::text from public.meter_guard_findings_v1('c1000000-0000-4000-8000-000000000004','2026-12-02 00:00+00')), 'meter_same_number/600', 'same number across an occupied stay');
select is((select details->>'meter' from public.meter_guard_findings_v1('c1000000-0000-4000-8000-000000000004','2026-12-02 00:00+00')), 'electric', 'the electric number repeated');

-- Property 8: only the water number did not move (electric ran 700 to 710).
select pg_temp.mk(8, 801, '2026-11-20', 3, 700, 710, 60, 60, '2026-11-20 06:00+00', null, 'checkout', null, '{same_as_last}');   -- the server's same_as_last note is what reports a water-only repeat
select is((select kind || '/' || (details->>'meter') || '/' || trim_scale((details->>'n')::numeric)::text from public.meter_guard_findings_v1('c1000000-0000-4000-8000-000000000008','2026-12-02 00:00+00')),
  'meter_same_number/water/60', 'a water-only repeat names the water meter and its number');

-- Property 5: checkout 10 Nov, sent 17 Nov: seven days late.
select pg_temp.mk(5, 501, '2026-11-10', 2, 700, 710, 70, 71, '2026-11-17 06:00+00', '2026-11-17 06:00+00', 'typed');
select is((select kind || '/' || (details->>'days') from public.meter_guard_findings_v1('c1000000-0000-4000-8000-000000000005','2026-12-02 00:00+00')), 'meter_late_entry/7', 'sent seven days after checkout');

-- Property 6: filed 28 Nov. Checkout 23 Nov is 5 days late; checkout 25 Nov is exactly 3 days, which is not late.
select pg_temp.mk(6, 601, '2026-11-23', 2, 800, 810, 80, 81, '2026-11-28 06:00+00', null, 'checkout');
select pg_temp.mk(6, 602, '2026-11-25', 2, 810, 820, 81, 82, '2026-11-28 06:05+00', null, 'checkout');
select is((select kind || '/' || reading_id || '/' || (details->>'days') from public.meter_guard_findings_v1('c1000000-0000-4000-8000-000000000006','2026-12-02 00:00+00')),
  'meter_late_entry/c4000000-0000-4000-8000-000000000601/5', 'only the 5 day report is late; exactly 3 days is not');
select is((select count(*) from public.meter_guard_findings_v1('c1000000-0000-4000-8000-000000000006','2026-12-02 00:00+00')), 1::bigint, 'and nothing else, the chain holds');

-- Property 7: nothing wrong, so nothing found (the Manila day decides: read 23:30 Manila on the checkout day = 15:30Z).
select pg_temp.mk(7, 701, '2026-11-20', 2, 900, 910, 90, 91, '2026-11-20 16:00+00', '2026-11-20 15:30+00', 'photo_exif');
select is((select count(*) from public.meter_guard_findings_v1('c1000000-0000-4000-8000-000000000007','2026-12-02 00:00+00')), 0::bigint, 'a clean reading raises nothing');

-- Constraints
select throws_ok($$update public.meter_readings set read_at_source = 'guess' where id = 'c4000000-0000-4000-8000-000000000701'$$, '23514', null, 'read_at_source takes only the four contract values');
select throws_ok($$update public.meter_readings set meter_notes = '{bogus}' where id = 'c4000000-0000-4000-8000-000000000701'$$, '23514', null, 'meter_notes takes only the four contract values');
select throws_ok($$update public.meter_readings set prev_reading_id = id where id = 'c4000000-0000-4000-8000-000000000701'$$, '23514', null, 'a reading cannot be its own previous reading');

-- Grants: API roles cannot run the guard; the service role can.
select ok(not has_function_privilege('anon','public.meter_guard_findings_v1(uuid,timestamptz)','execute'), 'anon cannot run the findings');
select ok(not has_function_privilege('authenticated','public.meter_guard_findings_v1(uuid,timestamptz)','execute'), 'authenticated cannot run the findings');
select ok(has_function_privilege('service_role','public.meter_guard_findings_v1(uuid,timestamptz)','execute'), 'service_role can run the findings');
select ok(has_function_privilege('anon','public.meter_counted_v1(public.meter_readings)','execute') and has_function_privilege('authenticated','public.meter_counted_v1(public.meter_readings)','execute')
          and has_function_privilege('service_role','public.meter_counted_v1(public.meter_readings)','execute'), 'the counted rule is callable by the roles that can call get_data_integrity_report (invoker function)');

-- The Health page calls get_data_integrity_report with the user session: it must run as authenticated and reach meter_counted_v1.
-- (the rehearsal copy has no table grants, pg_dump --no-acl, so the three tables it reads are granted here, inside the rolled-back test)
grant select on public.transactions, public.meter_readings, public.airbnb_reservations to authenticated;
create function pg_temp.report_as_authenticated() returns text language plpgsql as $f$
declare r jsonb;
begin
  set local role authenticated;
  begin
    r := public.get_data_integrity_report('c1000000-0000-4000-8000-000000000001');
  exception when others then
    reset role; return 'ERR ' || sqlstate || ' ' || sqlerrm;
  end;
  reset role;
  return case when r is not null and r ? 'issues_total' then 'ok' else 'bad shape' end;
end $f$;
select is(pg_temp.report_as_authenticated(), 'ok', 'get_data_integrity_report runs under the authenticated role (the admin Health page)');

select * from finish();
rollback;
