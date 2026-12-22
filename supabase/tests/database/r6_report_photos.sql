-- r6 set A (migration 20270129000300): cleaning_report_v1 / cleaning_reports_v1 read the photo list saved at submit (photo_manifest), say why a report is
-- incomplete in plain lines, give the cleaner's notes as lines and say when the photos are in Drive; staff_pay_history_v1 leaves a no-fee report out of open work.
-- The staff pay functions are fixed to the Cascade property, so the fixtures use it (uuids e6000300-..., names "Zz ..."). Every check is scoped to them.
-- Everything rolls back.
--   staff 01 cleaner, 02 admin.  reports s1 sent after r6 (photo list, incomplete), s2 before r6 (photo folder), s3 before r6, photos moved to Drive.
--   pay: s4 a second report of a stay (fee_amount 0), s5 a normal one; request q1 waiting (both lines), q2 paid (both lines).
begin;
select plan(26);

grant usage on schema public, auth, storage to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;
grant execute on function public.current_staff_authorized(text, uuid) to authenticated, service_role;

create function pg_temp.as_user(p_uid uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated', 'aal', 'aal1', 'iat', extract(epoch from now())::bigint - 60)::text, true),
         set_config('role', 'authenticated', true);
$$;
create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('e6000300-0000-4000-8000-0000000000' || p)::uuid $$;
create function pg_temp.f(p text) returns text language sql immutable as $$
  select '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd/e6000300-0000-4000-8000-000000000001/' || p $$;
grant execute on function pg_temp.as_user(uuid), pg_temp.id(text), pg_temp.f(text) to public;
create temp table _t(k text primary key, v jsonb);
grant all on _t to public;

-- 1-4 shape and grants
select has_column('public', 'cleaning_sessions', 'photo_manifest', 'cleaning_sessions.photo_manifest exists');
select throws_ok($$insert into public.cleaning_sessions(submission_id, cleaner_name, property_id, photo_manifest) values ('zz-r6p-bad', 'x', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', '[]')$$,
                 '23514', null, 'photo_manifest must be an object');
select ok((select bool_and(not has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('anon', p.oid, 'execute'))
             from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('r6_report_photos_v1', 'r6_report_reason_line_v1')),
          'the two helpers have no client grant');
select ok((select bool_and(has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('anon', p.oid, 'execute') and p.prosecdef
                           and p.proconfig @> array['search_path=""']) and count(*) = 2
             from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('cleaning_reports_v1', 'cleaning_report_v1')),
          'the report reads: authenticated only, security definer, empty search_path');

-- fixtures
insert into auth.users(id, email, raw_user_meta_data) values
  (pg_temp.id('01'), 'zz-r6p-01@example.com', '{"display_name": "Zz Cleaner"}'), (pg_temp.id('02'), 'zz-r6p-02@example.com', '{"display_name": "Zz Admin"}');
insert into public.properties(id, name, is_active) values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Cascade Hideaway', true) on conflict (id) do nothing;
insert into public.staff_access_profiles(user_id, role) values (pg_temp.id('01'), 'cleaner'), (pg_temp.id('02'), 'admin');
insert into public.staff_property_access(user_id, property_id) select pg_temp.id(u), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' from unnest(array['01', '02']) u;
insert into storage.buckets(id, name) values ('cleaning-photos', 'cleaning-photos') on conflict (id) do nothing;

insert into public.cleaning_sessions(id, submission_id, property_id, cleaner_name, cleaned_at, last_guest_name, cleaning_type, submitted_by_user_id,
                                     is_complete, incomplete_reasons, total_photo_count, notes, checklist_details, session_folder_id, session_folder_url, photo_manifest) values
  (pg_temp.id('51'), 'zz-r6p-s1', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Zz typed', now() - interval '1 hour', 'Zz Ana', 'turnover', pg_temp.id('01'),
   false, array['afterclean_short_1_of_5', 'meter_photos_1_of_2', 'water_reading_missing'], 4,
   E'[Stay Dates]: Check-in: 2026-12-20 · Check-out: 2026-12-22\n[Kitchen]: Used the last 2 garbage bags.\n[Bathroom]: [URGENT] Fan is very noisy',
   '[{"title": "Kitchen & Bathroom", "items": [{"text": "Sink", "checked": true}, {"text": "Fridge", "checked": false}, {"text": "Stove", "checked": false}]},
     {"title": "Weekly Deep Maintenance — week 4", "items": [{"text": "Exhaust fan", "checked": false}]}]',
   null, null,
   jsonb_build_object('v', 1, 'expected', 12, 'sent', 4, 'groups', jsonb_build_array(
     jsonb_build_object('key', 'before', 'name', 'Before cleaning', 'expected', 5, 'missing', '[]'::jsonb,
                        'photos', jsonb_build_array(jsonb_build_object('path', pg_temp.f('s1/pre1.jpg'), 'label', 'Before 1'), jsonb_build_object('path', pg_temp.f('s1/pre2.jpg'), 'label', 'Before 2'))),
     jsonb_build_object('key', 'after', 'name', 'After cleaning', 'expected', 5, 'missing', '["After cleaning photo", "After cleaning photo", "After cleaning photo", "After cleaning photo"]'::jsonb,
                        'photos', jsonb_build_array(jsonb_build_object('path', pg_temp.f('s1old/after1.jpg'), 'label', 'After 1'))),
     jsonb_build_object('key', 'meters', 'name', 'Meters', 'expected', 2, 'missing', '["Water meter"]'::jsonb,
                        'photos', jsonb_build_array(jsonb_build_object('path', pg_temp.f('s1/electric_meter_1.jpg'), 'label', 'Electric meter')))))),
  (pg_temp.id('52'), 'zz-r6p-s2', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Zz typed', now() - interval '2 hours', 'Zz Ben', 'turnover', pg_temp.id('01'),
   true, null, 2, E'[Bedroom]: Charger left in the drawer', null, 'zzDriveFolderId0002', null, null),
  (pg_temp.id('53'), 'zz-r6p-s3', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Zz typed', now() - interval '3 hours', 'Zz Cy', 'turnover', pg_temp.id('01'),
   true, null, 5, null, null, 'zzDriveFolderId0003', 'https://drive.google.com/drive/folders/zzr6p3', null);
-- s1: its three photos still stored, one under an older submission folder (a reload), plus a retake and a double upload that were never sent
insert into storage.objects(bucket_id, name, created_at)
select 'cleaning-photos', pg_temp.f(n), now() - interval '1 hour' + (o || ' seconds')::interval
  from unnest(array['s1/pre1.jpg', 's1/pre2.jpg', 's1old/after1.jpg', 's1/electric_meter_1.jpg', 's1/pre1-retake.jpg', 's1/pre2-again.jpg',
                    'zz-r6p-s2/a.jpg', 'zz-r6p-s2/water_meter.jpg']) with ordinality u(n, o);

-- 5-6 only an owner, admin or finance reads a report
select pg_temp.as_user(pg_temp.id('01'));
select throws_ok(format('select public.cleaning_report_v1(%L)', pg_temp.id('51')), '42501', null, 'a cleaner cannot read a report');
select throws_ok($$select public.cleaning_reports_v1('cleaning', 30)$$, '42501', null, 'a cleaner cannot read the list');
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('r1', public.cleaning_report_v1(pg_temp.id('51')) -> 'report'), ('r2', public.cleaning_report_v1(pg_temp.id('52')) -> 'report'),
                      ('r3', public.cleaning_report_v1(pg_temp.id('53')) -> 'report'), ('list', public.cleaning_reports_v1('cleaning', 100) -> 'rows');
reset role;

-- 7-15 a report sent after r6: the photo list
select is((select jsonb_agg(g ->> 'name') from _t, jsonb_array_elements(v -> 'photo_groups') g where k = 'r1'), '["Before cleaning", "After cleaning", "Meters"]'::jsonb,
          'photo_groups: the saved groups, in order');
select is((select v -> 'photo_groups' -> 2 -> 'missing' from _t where k = 'r1'), '["Water meter"]'::jsonb, 'a group lists what never came');
select is((select v -> 'photos' from _t where k = 'r1'),
          jsonb_build_array(pg_temp.f('s1/pre1.jpg'), pg_temp.f('s1/pre2.jpg'), pg_temp.f('s1old/after1.jpg'), pg_temp.f('s1/electric_meter_1.jpg')),
          'photos: the sent photos in list order, one under an older folder included, no retake or double upload');
select is((select v -> 'meters' -> 'photo_paths' from _t where k = 'r1'), jsonb_build_array(pg_temp.f('s1/electric_meter_1.jpg')), 'meters.photo_paths: the Meters group');
select is((select array[(v ->> 'photos_sent')::int, (v ->> 'photos_expected')::int] from _t where k = 'r1'), array[4, 12], 'photos_sent and photos_expected from the list');
select is((select v -> 'incomplete' from _t where k = 'r1'),
          '["No water meter reading", "No water meter photo", "4 photos sent, 12 expected", "2 checklist items not ticked in Kitchen & Bathroom"]'::jsonb,
          'incomplete: plain lines; the photo counts said once from the list; a weekly item is not a missed tick');
select is((select v -> 'notes' from _t where k = 'r1'), '[{"text": "Fan is very noisy", "urgent": true}, {"text": "Used the last 2 garbage bags.", "urgent": false}]'::jsonb,
          'notes: lines, urgent first, no stay dates line');
select ok((select v ->> 'notes_text' like '%Fan is very noisy%' and v ->> 'in_drive' = 'false' and v -> 'drive_url' = 'null'::jsonb from _t where k = 'r1'),
          'notes_text keeps the old text; photos still stored, so not in Drive; no Drive link yet');
select ok((select v ? 'sections' and v ? 'meters' and v ? 'reviewed_at' and v ? 'email_archived' and v ? 'incomplete_reasons' and v ->> 'kind' = 'cleaning' from _t where k = 'r1'),
          'every r5 key is still there');

-- 16-19 reports sent before r6
select ok((select not (v ? 'photo_groups') and v -> 'photos_expected' = 'null'::jsonb and (v ->> 'photos_sent')::int = 2 from _t where k = 'r2'),
          'an older report: no photo_groups, nothing expected, sent = the count saved at submit');
select is((select v -> 'photos' from _t where k = 'r2'), jsonb_build_array(pg_temp.f('zz-r6p-s2/a.jpg'), pg_temp.f('zz-r6p-s2/water_meter.jpg')),
          'an older report still lists its photo folder');
select ok((select v -> 'incomplete' = '[]'::jsonb and v ->> 'in_drive' = 'false' and v ->> 'drive_url' = 'https://drive.google.com/drive/folders/zzDriveFolderId0002' from _t where k = 'r2'),
          'a complete report: incomplete is []; the Drive folder link is built from its folder id');
select ok((select v ->> 'in_drive' = 'true' and v ->> 'drive_url' = 'https://drive.google.com/drive/folders/zzr6p3' and v -> 'photos' = '[]'::jsonb from _t where k = 'r3'),
          'photos removed after the Drive copy: in_drive, with the saved folder link');

-- 20-22 the list
select is((select jsonb_build_object('c', r -> 'photo_count', 'm', r -> 'missing_count', 'i', r -> 'incomplete', 'd', r -> 'in_drive')
             from _t, jsonb_array_elements(v) r where k = 'list' and r ->> 'id' = pg_temp.id('51')::text),
          '{"c": 4, "m": 5, "i": true, "d": false}'::jsonb, 'list row of a report with a photo list: sent, missing, incomplete');
select is((select jsonb_build_object('c', r -> 'photo_count', 'm', r -> 'missing_count', 'i', r -> 'incomplete', 'd', r -> 'in_drive')
             from _t, jsonb_array_elements(v) r where k = 'list' and r ->> 'id' = pg_temp.id('53')::text),
          '{"c": 5, "m": 0, "i": false, "d": true}'::jsonb, 'list row of an older report in Drive');
select ok((select bool_and(r ? 'stay_uid' and r ? 'guest_first' and r ? 'by_name' and r ? 'issues' and r ? 'next_stay_uid') from _t, jsonb_array_elements(v) r
            where k = 'list' and r ->> 'id' in (pg_temp.id('51')::text, pg_temp.id('52')::text)), 'list rows keep every r5 key');

-- 23-26 pay history: a report with no fee is not open work
insert into public.cleaning_sessions(id, submission_id, property_id, cleaner_name, checkout_date, cleaning_type, last_guest_name, submitted_by_user_id, fee_amount) values
  (pg_temp.id('54'), 'zz-r6p-s4', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Zz Cleaner', date '2026-01-10', 'turnover', 'Zz Guest', pg_temp.id('01'), 0),
  (pg_temp.id('55'), 'zz-r6p-s5', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Zz Cleaner', date '2026-01-12', 'turnover', 'Zz Guest', pg_temp.id('01'), null);
update public.cleaning_sessions set fee_amount = 0 where id = pg_temp.id('54');
insert into public.staff_pay_requests(id, property_id, payee_user_id, payee_name, idempotency_key, status, lines, total_amount, created_at,
                                      proof_file_unique_id, proof_sha256, proof_verdict, proof_reference, paid_at, paid_by_name) values
  (pg_temp.id('a1'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', pg_temp.id('01'), 'Zz Cleaner', 'zz-r6p-q1-key', 'requested',
   jsonb_build_array(jsonb_build_object('kind', 'clean', 'session_id', pg_temp.id('54')::text, 'date', '2026-01-10', 'type', 'turnover', 'amount', 500),
                     jsonb_build_object('kind', 'clean', 'session_id', pg_temp.id('55')::text, 'date', '2026-01-12', 'type', 'turnover', 'amount', 500)),
   1000, timestamptz '2026-01-13 02:00:00+00', null, null, null, null, null, null),
  (pg_temp.id('a2'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', pg_temp.id('01'), 'Zz Cleaner', 'zz-r6p-q2-key', 'paid',
   jsonb_build_array(jsonb_build_object('kind', 'clean', 'session_id', pg_temp.id('54')::text, 'date', '2026-01-10', 'type', 'turnover', 'amount', 500),
                     jsonb_build_object('kind', 'clean', 'session_id', pg_temp.id('55')::text, 'date', '2026-01-12', 'type', 'turnover', 'amount', 500)),
   1000, timestamptz '2026-01-13 03:00:00+00', 'zz-r6p-tg-2', repeat('d', 64), 'match', 'ZZR6P-REF-2', timestamptz '2026-01-14 03:00:00+00', 'Zz Admin');
select pg_temp.as_user(pg_temp.id('01'));
select is(public.staff_pay_history_v1(date '2026-01-01') ->> 'reason', 'not_authorized', 'pay history: a cleaner is still refused');
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('pay', public.staff_pay_history_v1(date '2026-01-01'));
reset role;
select is((select jsonb_agg(l ->> 'date') from _t, jsonb_array_elements(v -> 'open') r, jsonb_array_elements(r -> 'lines') l where k = 'pay' and r ->> 'id' = pg_temp.id('a1')::text),
          '["2026-01-12"]'::jsonb, 'open: the clean line of the no-fee report (10 Jan) is left out');
select is((select jsonb_array_length(r -> 'lines') from _t, jsonb_array_elements(v -> 'requests') r where k = 'pay' and r ->> 'id' = pg_temp.id('a2')::text), 2,
          'paid requests keep every line, as before');
select ok((select r ? 'ref' and r ? 'status' and r ? 'total' and r ? 'has_qr' and r ? 'proof_path' and (r ->> 'total')::numeric = 1000
             from _t, jsonb_array_elements(v -> 'open') r where k = 'pay' and r ->> 'id' = pg_temp.id('a1')::text), 'the open row keeps its PR 124 shape and stored total');

select * from finish();
rollback;
