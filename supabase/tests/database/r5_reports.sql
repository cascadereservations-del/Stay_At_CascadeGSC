-- r5_server_20270128 (migration 20270128000300): laundry_handoffs + laundry_handoff_log_v1, cleaning_reports_v1, cleaning_report_v1, cleaning_report_review_v1.
-- Synthetic fixtures only (uuids e5000300-..., names "Zz ..."); every check is scoped to them because a real backup holds real reports. Fixture rows run as
-- the owner role; only the RPC calls run as the staff roles. Everything rolls back.
--   house b1 (b2 another).  staff a1 admin b1 ("Zz Admin"), c1 cleaner b1 ("Zz Cleaner"), l1 laundry b1 ("Zz Laundry"), f1 finance b1, x2 admin b2.
begin;
select plan(34);

grant usage on schema public, auth, storage to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;
grant execute on function public.current_staff_authorized(text, uuid) to authenticated, service_role;

create function pg_temp.as_user(p_uid uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated', 'aal', 'aal1', 'iat', extract(epoch from now())::bigint - 60)::text, true),
         set_config('role', 'authenticated', true);
$$;
create function pg_temp.try(p text) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  execute p into r;
  return coalesce(r, 'null'::jsonb);
exception when others then
  return jsonb_build_object('err', sqlstate);
end $f$;
create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('e5000300-0000-4000-8000-0000000000' || p)::uuid $$;
create function pg_temp.d(n int) returns date language sql stable as $$ select (now() at time zone 'Asia/Manila')::date + n $$;
grant execute on function pg_temp.as_user(uuid), pg_temp.try(text), pg_temp.id(text), pg_temp.d(int) to public;
create temp table _t(k text primary key, v jsonb);
grant all on _t to public;

-- 1-6 shape and grants
select has_table('public', 'supplies_handoffs', 'supplies_handoffs exists');
select ok((select c.relrowsecurity from pg_class c where c.oid = 'public.supplies_handoffs'::regclass) and (select c.relrowsecurity from pg_class c where c.oid = 'public.cleaning_report_reviews'::regclass)
      and not has_table_privilege('authenticated', 'public.supplies_handoffs', 'select') and not has_table_privilege('authenticated', 'public.cleaning_report_reviews', 'select')
      and not has_table_privilege('anon', 'public.supplies_handoffs', 'select'), 'both tables: RLS on, no client grant');
select ok((select bool_and(has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('anon', p.oid, 'execute') and p.prosecdef
                           and p.proconfig @> array['search_path=""']) and count(*) = 5
             from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('laundry_handoff_log_v1', 'supplies_handoff_log_v1', 'cleaning_reports_v1', 'cleaning_report_v1', 'cleaning_report_review_v1')),
          'the five RPCs (laundry_handoff_log_v1 is the old name of supplies_handoff_log_v1): authenticated only, security definer, empty search_path');
select ok(exists (select 1 from pg_indexes where schemaname = 'public' and tablename = 'cleaning_sessions' and indexname = 'cleaning_sessions_property_cleaned_idx'), 'index cleaning_sessions (property_id, cleaned_at desc)');

-- fixtures
insert into auth.users(id, email, raw_user_meta_data) values
  (pg_temp.id('01'), 'zz-r5r-01@example.com', '{"display_name": "Zz Admin"}'), (pg_temp.id('02'), 'zz-r5r-02@example.com', '{"display_name": "Zz Cleaner"}'),
  (pg_temp.id('03'), 'zz-r5r-03@example.com', '{"display_name": "Zz Laundry"}'), (pg_temp.id('04'), 'zz-r5r-04@example.com', '{"display_name": "Zz Finance"}'),
  (pg_temp.id('06'), 'zz-r5r-06@example.com', '{"display_name": "Zz Other Admin"}');
insert into public.properties(id, name, is_active) values (pg_temp.id('b1'), 'Zz R5R House', true), (pg_temp.id('b2'), 'Zz R5R Other', true);
insert into public.staff_access_profiles(user_id, role) values (pg_temp.id('01'), 'admin'), (pg_temp.id('02'), 'cleaner'), (pg_temp.id('03'), 'laundry'), (pg_temp.id('04'), 'finance'), (pg_temp.id('06'), 'admin');
insert into public.staff_property_access(user_id, property_id) select pg_temp.id(u), pg_temp.id('b1') from unnest(array['01', '02', '03', '04']) u;
insert into public.staff_property_access(user_id, property_id) values (pg_temp.id('06'), pg_temp.id('b2'));
insert into public.calendar_events(id, property_id, uid, source, checkin_date, checkout_date, guest_name, status) values
  (pg_temp.id('e1'), pg_temp.id('b1'), 'zz-r5r-1', 'airbnb', pg_temp.d(-3), pg_temp.d(-1), 'Zz Ana Reyes', 'confirmed'),
  (pg_temp.id('e2'), pg_temp.id('b1'), 'zz-r5r-2', 'airbnb', pg_temp.d(1), pg_temp.d(4), 'Ben Cruz', 'confirmed'),
  (pg_temp.id('e3'), pg_temp.id('b1'), 'zz-r5r-3', 'airbnb', pg_temp.d(9), pg_temp.d(11), 'Zz Cancelled Guest', 'cancelled'),
  (pg_temp.id('e4'), pg_temp.id('b1'), 'zz-r5r-4', 'airbnb', pg_temp.d(6), pg_temp.d(8), 'Zz Far Guest', 'confirmed');
insert into public.cleaning_sessions(id, submission_id, property_id, cleaner_name, cleaned_at, last_guest_name, checkin_date, checkout_date, completion_pct, issue_count,
                                     checklist_details, cleaning_type, submitted_by_user_id, session_folder_id) values
  (pg_temp.id('51'), 'zz-r5r-sub1', pg_temp.id('b1'), 'Zz typed name', now() - interval '1 day', 'Zz Ana Reyes', pg_temp.d(-3), pg_temp.d(-1), 90, 2,
   '[{"title": "Bedroom", "icon": "x", "items": [{"text": "Bed made", "checked": true, "critical": false}, {"text": "Mirror wiped", "checked": false, "critical": false}]},
     {"title": "Confirm & Leave", "icon": "x", "items": [{"text": "Door locked", "checked": true, "critical": true}, {"text": "Aircon off — still running", "checked": false, "critical": true}]}]',
   'turnover', pg_temp.id('02'), 'zz-folder'),
  (pg_temp.id('52'), 'zz-r5r-sub2', pg_temp.id('b2'), 'Zz other house cleaner', now() - interval '2 days', 'Zz Other', null, null, 100, 0, null, 'turnover', null, null);
insert into public.meter_readings(id, session_id, property_id, electric_curr, electric_delta, water_curr, water_delta, recorded_at) values
  (pg_temp.id('61'), pg_temp.id('51'), pg_temp.id('b1'), 1234.5, 12.5, 88.123, 1.2, now() - interval '1 day');
insert into storage.objects(bucket_id, name, created_at)
select 'cleaning-photos', pg_temp.id('b1')::text || '/' || pg_temp.id('02')::text || '/zz-r5r-sub1/' || n, now() - interval '1 day' + (o || ' seconds')::interval
  from unnest(array['a-after1.jpg', 'b-meter-electric.jpg']) with ordinality u(n, o)
 where exists (select 1 from storage.buckets where id = 'cleaning-photos');

-- 5-11 the laundry saves a hand-off
select pg_temp.as_user(pg_temp.id('03'));
insert into _t values ('h1', pg_temp.try($$select public.laundry_handoff_log_v1('zz-r5r-2', '[{"name": "Towels", "qty": 4}, {"name": "Chocolate", "short": true}, "Welcome note"]'::jsonb, '  Water bottles come later  ')$$));
insert into _t values ('h2', pg_temp.try($$select public.laundry_handoff_log_v1('zz-r5r-2', '[{"name": "Towels", "qty": 4}, {"name": "Chocolate", "done": false}]'::jsonb, null)$$));
insert into _t values ('h_bad', pg_temp.try($$select public.laundry_handoff_log_v1('zz-r5r-2', '[{"qty": 4}]'::jsonb, null)$$));
insert into _t values ('h_cancelled', pg_temp.try($$select public.laundry_handoff_log_v1('zz-r5r-3', '[]'::jsonb, null)$$));
insert into _t values ('h_far', pg_temp.try($$select public.laundry_handoff_log_v1('zz-r5r-4', '[]'::jsonb, null)$$));
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('h_cleaner', pg_temp.try($$select public.laundry_handoff_log_v1('zz-r5r-2', '[]'::jsonb, null)$$));
reset role;
select ok((select v ->> 'ok' = 'true' and v ->> 'created' = 'true' and (v ->> 'version')::int = 1 from _t where k = 'h1'), 'the laundry saves a hand-off');
select ok((select v ->> 'created' = 'false' and (v ->> 'version')::int = 2 and v ->> 'id' = (select v ->> 'id' from _t where k = 'h1') from _t where k = 'h2'), 'the same stay again updates the same row');
select is((select items from public.supplies_handoffs where id = (select (v ->> 'id')::uuid from _t where k = 'h1')),
          '[{"name": "Towels", "qty": 4, "done": true, "short": false}, {"name": "Chocolate", "qty": null, "done": false, "short": false}]'::jsonb, 'items are normalised');
select is((select v ->> 'err' from _t where k = 'h_bad'), '22023', 'an item with no name is refused');
select is((select v ->> 'err' from _t where k = 'h_cancelled'), 'P0002', 'a cancelled stay is not a stay');
select is((select v ->> 'err' from _t where k = 'h_cleaner'), '42501', 'only the laundry role saves a hand-off');
select is((select v ->> 'err' from _t where k = 'h_far'), '22023', 'a stay that checks in after tomorrow is refused');
select pg_temp.as_user(pg_temp.id('03'));
select public.laundry_handoff_log_v1('zz-r5r-1', '[{"name": "Sheets", "short": true}]'::jsonb, 'Zz short one sheet');
reset role;

-- 12-19 the lists
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('l_clean', pg_temp.try($$select public.cleaning_reports_v1('cleaning', 30)$$));
insert into _t values ('l_laundry', pg_temp.try($$select public.cleaning_reports_v1('laundry', 30)$$));
insert into _t values ('l_badkind', pg_temp.try($$select public.cleaning_reports_v1('kitchen', 30)$$));
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('l_cleaner', pg_temp.try($$select public.cleaning_reports_v1('cleaning', 30)$$));
select pg_temp.as_user(pg_temp.id('03'));
insert into _t values ('l_laundry_role', pg_temp.try($$select public.cleaning_reports_v1('laundry', 30)$$));
reset role;
select ok((select v -> 'rows' @> jsonb_build_array(jsonb_build_object('id', pg_temp.id('51'), 'kind', 'cleaning', 'stay_uid', 'zz-r5r-1', 'guest_first', 'Zz', 'by_name', 'Zz Cleaner',
                                                                  'issues', 2, 'reviewed_at', null, 'reviewed_by_name', null)) from _t where k = 'l_clean'),
          'finance lists the cleaning report: stay, first name, the registered account''s name, issues');
select ok((select not (v -> 'rows' @> jsonb_build_array(jsonb_build_object('id', pg_temp.id('52')))) from _t where k = 'l_clean'), 'a report of another house is not listed');
select ok((select v -> 'rows' @> jsonb_build_array(jsonb_build_object('kind', 'supplies', 'stay_uid', 'zz-r5r-2', 'guest_first', 'Ben', 'by_name', 'Zz Laundry', 'issues', 1,
                                                                  'next_stay_uid', 'zz-r5r-2', 'next_guest_first', 'Ben')) from _t where k = 'l_laundry'),
          'the laundry list: hand-off, by name, one item not packed, prepared for its own stay');
select ok((select v -> 'rows' @> jsonb_build_array(jsonb_build_object('id', pg_temp.id('51'), 'next_stay_uid', 'zz-r5r-2', 'next_guest_first', 'Ben')) from _t where k = 'l_clean'),
          'the cleaning list: the arriving stay the clean prepared (next_stay_uid, next_guest_first)');
select is((select jsonb_array_length(v -> 'rows') from (select (select v from _t where k = 'l_laundry') v) x where true) >= 2, true, 'both hand-offs are listed');
select is((select v ->> 'err' from _t where k = 'l_badkind'), '22023', 'an unknown kind is refused');
select is((select v ->> 'err' from _t where k = 'l_cleaner'), '42501', 'a cleaner cannot list reports');
select is((select v ->> 'err' from _t where k = 'l_laundry_role'), '42501', 'the laundry cannot list reports');

-- 20-25 one report
insert into _t select 'hid', jsonb_build_object('id', h.id) from public.supplies_handoffs h where h.stay_uid = 'zz-r5r-1' and h.property_id = pg_temp.id('b1');
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('r1', pg_temp.try($$select public.cleaning_report_v1('e5000300-0000-4000-8000-000000000051')$$));
insert into _t values ('r_other', pg_temp.try($$select public.cleaning_report_v1('e5000300-0000-4000-8000-000000000052')$$));
insert into _t values ('r_laundry', pg_temp.try(format('select public.cleaning_report_v1(%L)', (select v ->> 'id' from _t where k = 'hid'))));
reset role;
select is((select v -> 'report' -> 'sections' from _t where k = 'r1'), jsonb_build_array(
            jsonb_build_object('name', 'Bedroom', 'done', 1, 'total', 2, 'issues', jsonb_build_array(jsonb_build_object('text', 'Mirror wiped', 'photo_path', null))),
            jsonb_build_object('name', 'Confirm & Leave', 'done', 1, 'total', 2, 'issues', jsonb_build_array(jsonb_build_object('text', 'Aircon off — still running', 'photo_path', null)))),
          'sections: done, total and the unchecked items as issues');
select ok((select v -> 'report' -> 'meters' @> jsonb_build_object('power', 1234.5, 'water', 88.123, 'power_used', 12.5) from _t where k = 'r1'), 'meters: the readings of the session');
select ok((select v -> 'report' @> jsonb_build_object('stay_uid', 'zz-r5r-1', 'next_stay_uid', 'zz-r5r-2', 'next_guest_first', 'Ben') from _t where k = 'r1')
          and (select v -> 'report' @> jsonb_build_object('next_stay_uid', 'zz-r5r-1') from _t where k = 'r_laundry'), 'one report: next_stay_uid and next_guest_first');
select ok((select (select count(*) from storage.buckets where id = 'cleaning-photos') = 0
                  or (jsonb_array_length(v -> 'report' -> 'photos') = 2 and jsonb_array_length(v -> 'report' -> 'meters' -> 'photo_paths') = 1) from _t where k = 'r1'),
          'photos: the session folder in cleaning-photos, meter photos apart');
select ok((select v -> 'report' -> 'email_sent_at' = 'null'::jsonb and v -> 'report' ->> 'email_archived' = 'true' and v -> 'report' ->> 'by_name' = 'Zz Cleaner' from _t where k = 'r1'),
          'email_sent_at null (not recorded), email_archived from the Drive archive, the account name');
select is((select v ->> 'err' from _t where k = 'r_other'), 'P0002', 'a report of another house is not found');
select ok((select v -> 'report' ->> 'kind' = 'supplies' and v -> 'report' -> 'sections' -> 0 ->> 'total' = '1'
                  and v -> 'report' -> 'sections' -> 0 -> 'issues' -> 0 ->> 'text' = 'Sheets (short)' and v -> 'report' ->> 'notes' = 'Zz short one sheet' from _t where k = 'r_laundry'),
          'a laundry hand-off reads as a report with its short item');

-- 26-30 the shared review mark
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('rv_finance', pg_temp.try($$select public.cleaning_report_review_v1('e5000300-0000-4000-8000-000000000051')$$));
select pg_temp.as_user(pg_temp.id('06'));
insert into _t values ('rv_other_admin', pg_temp.try($$select public.cleaning_report_review_v1('e5000300-0000-4000-8000-000000000051')$$));
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('rv1', pg_temp.try($$select public.cleaning_report_review_v1('e5000300-0000-4000-8000-000000000051')$$));
insert into _t values ('rv2', pg_temp.try($$select public.cleaning_report_review_v1('e5000300-0000-4000-8000-000000000051')$$));
reset role;
select is((select v ->> 'err' from _t where k = 'rv_finance'), '42501', 'finance cannot mark reviewed');
select is((select v ->> 'err' from _t where k = 'rv_other_admin'), 'P0002', 'an admin of another house does not find it');
select ok((select v ->> 'ok' = 'true' and v ->> 'reviewed_by_name' = 'Zz Admin' and v ->> 'reviewed_at' is not null from _t where k = 'rv1'), 'an admin marks it reviewed');
select ok((select v ->> 'reviewed_at' = (select v ->> 'reviewed_at' from _t where k = 'rv1') from _t where k = 'rv2')
          and (select count(*) = 1 from public.cleaning_report_reviews where report_id = pg_temp.id('51')), 'a second mark returns the first; one row');
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('l_after', pg_temp.try($$select public.cleaning_reports_v1('cleaning', 30)$$));
reset role;
select ok((select v -> 'rows' @> jsonb_build_array(jsonb_build_object('id', pg_temp.id('51'), 'reviewed_by_name', 'Zz Admin')) from _t where k = 'l_after'), 'every reader sees the shared mark');

-- review fix: re-saving a hand-off moves handed_at to now and clears its review mark
select pg_temp.as_user(pg_temp.id('01'));
select public.cleaning_report_review_v1((select (v ->> 'id')::uuid from _t where k = 'hid'));
reset role;
update public.supplies_handoffs set handed_at = now() - interval '2 days' where id = (select (v ->> 'id')::uuid from _t where k = 'hid');
update public.cleaning_report_reviews set reviewed_at = now() - interval '1 day' where report_id = (select (v ->> 'id')::uuid from _t where k = 'hid');
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('l_rv_before', pg_temp.try($$select public.cleaning_reports_v1('laundry', 30)$$));
reset role;
select ok((select v -> 'rows' @> jsonb_build_array(jsonb_build_object('id', (select v ->> 'id' from _t where k = 'hid'), 'reviewed_by_name', 'Zz Admin')) from _t where k = 'l_rv_before'),
          'the hand-off was reviewed (a day ago)');
select pg_temp.as_user(pg_temp.id('03'));
insert into _t values ('h_resave', pg_temp.try($$select public.laundry_handoff_log_v1('zz-r5r-1', '[{"name": "Sheets"}]'::jsonb, null)$$));
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('l_rv_after', pg_temp.try($$select public.cleaning_reports_v1('laundry', 30)$$));
insert into _t values ('r_rv_after', pg_temp.try(format('select public.cleaning_report_v1(%L)', (select v ->> 'id' from _t where k = 'hid'))));
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('rv_again', pg_temp.try(format('select public.cleaning_report_review_v1(%L)', (select v ->> 'id' from _t where k = 'hid'))));
reset role;
select ok((select v ->> 'created' = 'false' from _t where k = 'h_resave')
          and (select handed_at = now() from public.supplies_handoffs where id = (select (v ->> 'id')::uuid from _t where k = 'hid'))
          and (select v -> 'rows' @> jsonb_build_array(jsonb_build_object('id', (select v ->> 'id' from _t where k = 'hid'), 'reviewed_at', null, 'reviewed_by_name', null)) from _t where k = 'l_rv_after')
          and (select v -> 'report' -> 'reviewed_at' = 'null'::jsonb from _t where k = 'r_rv_after'),
          're-save: handed_at is now and the hand-off reads as unreviewed again');
select ok((select (v ->> 'reviewed_at')::timestamptz = now() from _t where k = 'rv_again')
          and (select count(*) = 1 from public.cleaning_report_reviews where report_id = (select (v ->> 'id')::uuid from _t where k = 'hid')),
          'a new mark replaces the old one (still one row)');

select * from finish();
rollback;
