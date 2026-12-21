-- r5_server_20270128 (migrations 20270128000500 and 20270128000600): the role 'supplies' (owner 2026-12-21: "rename laundry (word and function) to
-- supplies"). A supplies account can do everything a laundry account could; the old value 'laundry' still works the same; a person is never named
-- by a role word; an account with no registered name is marked needs_name; the data step leaves no laundry value and keeps an exact audit.
-- Synthetic fixtures only (uuids e5000600-..., stay uids zz-r5s-...); every check is scoped to them. Fixture rows run as the owner role; only the RPC
-- calls run as authenticated. Everything rolls back. (The data step's exact rollback is rehearsed on the scratch copy: see the release contract.)
--   house b1 (the Cascade property, which the pay functions are fixed to).  s1 supplies "Zz Supplies"  l1 laundry (old value) "Zz Old Value"
--   n1 supplies with no registered name  c1 cleaner "Zz Cleaner"  a1 admin "Zz Admin"
begin;
select plan(40);

grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;
grant execute on function public.current_staff_authorized(text, uuid) to authenticated, service_role;
do $sr$ begin if not (select rolbypassrls from pg_roles where rolname = 'service_role') then alter role service_role bypassrls; end if; end $sr$;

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
create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('e5000600-0000-4000-8000-0000000000' || p)::uuid $$;
grant execute on function pg_temp.as_user(uuid), pg_temp.try(text), pg_temp.id(text) to public;
create temp table _t(k text primary key, v jsonb);
grant all on _t to public;

-- 1-4 the data step and the checks
select ok(not exists (select 1 from public.staff_access_profiles where role = 'laundry') and not exists (select 1 from public.item_requests where requester_role = 'laundry')
      and not exists (select 1 from public.stay_prep_answers where role = 'laundry') and not exists (select 1 from public.supply_reminders where 'laundry' = any(audience_roles) and not 'supplies' = any(audience_roles)),
          'after the data step no account, request, answer or push audience holds only the old value laundry');
select ok((select c.relrowsecurity from pg_class c where c.oid = 'public.r5_supplies_role_audit'::regclass)
      and not has_table_privilege('authenticated', 'public.r5_supplies_role_audit', 'select') and not has_table_privilege('anon', 'public.r5_supplies_role_audit', 'select')
      and not has_table_privilege('service_role', 'public.r5_supplies_role_audit', 'select'), 'the data audit: RLS on, no client grant');
select ok((select bool_and(pg_get_constraintdef(c.oid) like '%''supplies''%' and pg_get_constraintdef(c.oid) like '%''laundry''%') and count(*) = 3 from pg_constraint c
            where c.conname in ('staff_access_profiles_role_check', 'item_requests_requester_role_check', 'stay_prep_answers_role_check')), 'the three role checks take supplies and laundry');
select ok(not has_function_privilege('authenticated', 'public.r5_is_supplies_role(text)', 'execute') and not has_function_privilege('anon', 'public.r5_role_norm_v1(text)', 'execute')
      and public.r5_is_supplies_role('supplies') and public.r5_is_supplies_role('laundry') and not public.r5_is_supplies_role('cleaner') and not public.r5_is_supplies_role(null)
      and public.r5_role_norm_v1('laundry') = 'supplies' and public.r5_role_norm_v1('cleaner') = 'cleaner', 'the helpers: internal, supplies = laundry, nothing else');

-- 5-8 the role matrix: supplies = laundry = read_operations + report_supply
select ok(public.staff_access_allowed('supplies', 'read_operations', null, null) and public.staff_access_allowed('supplies', 'report_supply', null, null)
      and not public.staff_access_allowed('supplies', 'submit_cleaning', null, null) and not public.staff_access_allowed('supplies', 'manage_operations', null, null)
      and not public.staff_access_allowed('supplies', 'read_finance', null, null), 'supplies: read_operations and report_supply only');
select ok((select bool_and(public.staff_access_allowed('supplies', a, null, null) = public.staff_access_allowed('laundry', a, null, null))
             from unnest(array['manage_staff', 'approve_payment', 'read_finance', 'read_operations', 'manage_operations', 'inspect_cleaning', 'submit_cleaning', 'manage_inventory',
                               'manage_maintenance', 'manage_privacy', 'manage_booking', 'approve_refund', 'publish_rate_policy', 'manage_guest_inbox', 'report_supply',
                               'read_guest_inbox_limited']) a), 'supplies and laundry hold exactly the same actions');
select ok(pg_get_functiondef('public.manage_staff_access(uuid,text,text,uuid[],text)'::regprocedure) like '%''maintenance'',''laundry'',''supplies'')%', 'manage_staff_access takes supplies');
select ok(public.s137_role_label_v1('supplies') = 'Supplies' and public.s137_role_label_v1('laundry') = 'Supplies' and public.r5_role_label_v1('supplies') = 'Supplies'
      and public.r5_role_label_v1('laundry') = 'Supplies', 'the role word is Supplies for both values');

-- fixtures
insert into auth.users(id, email, raw_user_meta_data, raw_app_meta_data) values
  (pg_temp.id('01'), 'zz-r5s-01@example.com', '{"display_name": "Zz Supplies"}', '{"role": "supplies"}'),
  (pg_temp.id('02'), 'zz-r5s-02@example.com', '{"display_name": "Zz Old Value"}', '{"role": "laundry"}'),
  (pg_temp.id('03'), 'zz-r5s-03@example.com', '{}', '{"role": "supplies"}'),
  (pg_temp.id('04'), 'zz-r5s-04@example.com', '{"display_name": "Zz Cleaner"}', '{}'),
  (pg_temp.id('05'), 'zz-r5s-05@example.com', '{"display_name": "Zz Admin"}', '{}');
insert into public.properties(id, name, is_active) values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Cascade Hideaway', true) on conflict (id) do nothing;
insert into public.staff_access_profiles(user_id, role) values (pg_temp.id('01'), 'supplies'), (pg_temp.id('02'), 'laundry'), (pg_temp.id('03'), 'supplies'),
  (pg_temp.id('04'), 'cleaner'), (pg_temp.id('05'), 'admin');
insert into public.staff_property_access(user_id, property_id) select pg_temp.id(u), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' from unnest(array['01', '02', '03', '04', '05']) u;
insert into public.staff_push_subscriptions(id, user_id, endpoint, p256dh, auth, topics) values
  (pg_temp.id('a1'), pg_temp.id('01'), 'https://push.example.com/zz-r5s-1', repeat('a', 87), repeat('b', 22), array['notices']),
  (pg_temp.id('a2'), pg_temp.id('02'), 'https://push.example.com/zz-r5s-2', repeat('a', 87), repeat('b', 22), array['notices']),
  (pg_temp.id('a4'), pg_temp.id('04'), 'https://push.example.com/zz-r5s-4', repeat('a', 87), repeat('b', 22), array['notices']);
insert into public.staff_role_pay_rates(property_id, role, effective_from, rate, note)
select '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'supplies', date '1900-01-01', 300, 'zz r5 baseline'
 where not exists (select 1 from public.staff_role_pay_rates where property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' and role = 'supplies');
insert into public.calendar_events(id, property_id, uid, source, checkin_date, checkout_date, guest_name, status) values
  (pg_temp.id('e1'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-r5s-1', 'airbnb', (now() at time zone 'Asia/Manila')::date, (now() at time zone 'Asia/Manila')::date + 2, 'Zz Ana Reyes', 'confirmed'),
  (pg_temp.id('e2'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-r5s-2', 'airbnb', (now() at time zone 'Asia/Manila')::date + 1, (now() at time zone 'Asia/Manila')::date + 3, 'Zz Ben Cruz', 'confirmed');

-- 9-12 the gate, as the account sees it
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('s_read', to_jsonb(public.current_staff_authorized('read_operations', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd')));
insert into _t values ('s_supply', to_jsonb(public.current_staff_authorized('report_supply', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd')));
insert into _t values ('s_marks', pg_temp.try($$select public.staff_stay_marks_v1('zz-r5s-1', null)$$));
insert into _t values ('s_tick', pg_temp.try($$select public.staff_prep_tick_v1('zz-r5s-1', 'p:Welcome note', true)$$));
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('l_marks', pg_temp.try($$select public.staff_stay_marks_v1('zz-r5s-1', null)$$));
reset role;
select ok((select v = 'true'::jsonb from _t where k = 's_read') and (select v = 'true'::jsonb from _t where k = 's_supply'), 'a supplies account reads operations and reports supplies');
select ok((select coalesce(v ->> 'reason', '') <> 'not_authorized' and not (v ? 'err') from _t where k = 's_marks'), 'a supplies account reads the Prepare marks');
select ok((select coalesce(v ->> 'reason', '') <> 'not_authorized' and not (v ? 'err') from _t where k = 's_tick'), 'a supplies account ticks Prepare');
select ok((select coalesce(v ->> 'reason', '') <> 'not_authorized' and not (v ? 'err') from _t where k = 'l_marks'), 'the old value laundry still reads the Prepare marks');

-- 13-17 the hand-off push (prep_handoff_v1), new words and old
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('h_new', pg_temp.try($$select public.prep_handoff_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-r5s-1', 'supplies_ready', null)$$));
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('h_old', pg_temp.try($$select public.prep_handoff_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-r5s-2', 'laundry_ready', null)$$));
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('h_tell', pg_temp.try($$select public.prep_handoff_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-r5s-1', 'tell_supplies', 'Zz two towels')$$));
insert into _t values ('h_cleaner_ready', pg_temp.try($$select public.prep_handoff_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-r5s-2', 'supplies_ready', null)$$));
reset role;
select ok((select v ->> 'ok' = 'true' from _t where k = 'h_new') and (select v ->> 'ok' = 'true' from _t where k = 'h_old'), 'supplies marks ready with the new word, the old value with the old word');
select is((select s.push_title from public.supply_reminders s where s.kind = 'prep_laundry_ready' and s.ref = 'zz-r5s-1' and s.property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'),
          'Supplies ready: standard set packed', 'the push says Supplies, never Laundry');
select is((select s.audience_roles from public.supply_reminders s where s.kind = 'prep_tell_laundry' and s.ref = 'zz-r5s-1' and s.property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'),
          array['supplies', 'laundry'], 'tell supplies: the audience names both values');
select is((select v ->> 'reason' from _t where k = 'h_cleaner_ready'), 'not_authorized', 'a cleaner cannot mark the supplies side ready');
select ok(public.s137_other_side_v1('supplies') = array['cleaner', 'inspector'] and public.s137_other_side_v1('laundry') = array['cleaner', 'inspector']
      and public.s137_other_side_v1('cleaner') = array['supplies', 'laundry'] and public.s137_other_side_v1('admin') = array['cleaner', 'inspector', 'supplies', 'laundry'],
          'the other side of supplies is the cleaner side, and back');

-- 18-20 push routing: an audience naming either value reaches accounts of either value
select ok((select array_agg(r.id order by r.id) from public.staff_push_role_recipients_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', array['laundry'], null, null) r
            where r.id in (pg_temp.id('a1'), pg_temp.id('a2'), pg_temp.id('a4'))) = array[pg_temp.id('a1'), pg_temp.id('a2')], 'audience laundry: the supplies and the laundry account');
select ok((select array_agg(r.id order by r.id) from public.staff_push_role_recipients_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', array['supplies'], null, null) r
            where r.id in (pg_temp.id('a1'), pg_temp.id('a2'), pg_temp.id('a4'))) = array[pg_temp.id('a1'), pg_temp.id('a2')], 'audience supplies: the same two');
select ok((select array_agg(r.id order by r.id) from public.staff_push_role_recipients_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', array['cleaner'], null, null) r
            where r.id in (pg_temp.id('a1'), pg_temp.id('a2'), pg_temp.id('a4'))) = array[pg_temp.id('a4')], 'audience cleaner: the cleaner only');

-- 21-22 the front door: no button for supplies either
select ok(not public.entry_role_ok(pg_temp.id('01')) and not public.entry_role_ok(pg_temp.id('02')) and public.entry_role_ok(pg_temp.id('04')), 'no door button for supplies or laundry; the cleaner keeps it');
select ok(pg_get_functiondef('public.entry_owner_overview_v1(uuid)'::regprocedure) like '%p.role not in (''supplies'', ''laundry'')%', 'the owner''s door list leaves out supplies like laundry');

-- 23-26 hand-offs and reports
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('ho_new', pg_temp.try($$select public.supplies_handoff_log_v1('zz-r5s-1', '[{"name": "Towels", "qty": 4}]'::jsonb, null)$$));
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('ho_old', pg_temp.try($$select public.laundry_handoff_log_v1('zz-r5s-2', '["Sheets"]'::jsonb, null)$$));
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('ho_cleaner', pg_temp.try($$select public.supplies_handoff_log_v1('zz-r5s-1', '[]'::jsonb, null)$$));
select pg_temp.as_user(pg_temp.id('05'));
insert into _t values ('rep_new', pg_temp.try($$select public.cleaning_reports_v1('supplies', 100)$$));
insert into _t values ('rep_old', pg_temp.try($$select public.cleaning_reports_v1('laundry', 100)$$));
reset role;
select ok((select v ->> 'ok' = 'true' from _t where k = 'ho_new') and (select v ->> 'ok' = 'true' from _t where k = 'ho_old'), 'supplies saves a hand-off; the old value through the old name too');
select is((select v ->> 'err' from _t where k = 'ho_cleaner'), '42501', 'a cleaner cannot save a supplies hand-off');
select ok((select v ->> 'kind' = 'supplies' and v -> 'rows' @> jsonb_build_array(jsonb_build_object('stay_uid', 'zz-r5s-1', 'kind', 'supplies', 'by_name', 'Zz Supplies'),
                                                                               jsonb_build_object('stay_uid', 'zz-r5s-2', 'kind', 'supplies', 'by_name', 'Zz Old Value')) from _t where k = 'rep_new'),
          'the supplies reports, kind supplies, by the registered names');
select ok((select v from _t where k = 'rep_old') = (select v from _t where k = 'rep_new'), 'cleaning_reports_v1(''laundry'') is the same answer');

-- 27-32 pay
insert into _t select 'run', jsonb_build_array(jsonb_build_object('id', h.id)) from public.supplies_handoffs h where h.stay_uid = 'zz-r5s-1' and h.property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('cand', pg_temp.try('select public.staff_pay_candidates_v1()'));
insert into _t values ('req', pg_temp.try(format($$select public.staff_pay_request_create_v2(%L::jsonb, '{}'::uuid[], '[]'::jsonb, '[]'::jsonb, 'zz-r5s-key-1')$$, (select v from _t where k = 'run'))));
select pg_temp.as_user(pg_temp.id('03'));
insert into _t values ('cand_noname', pg_temp.try('select public.staff_pay_candidates_v1()'));
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('cand_old', pg_temp.try('select public.staff_pay_candidates_v1()'));
select pg_temp.as_user(pg_temp.id('05'));
insert into _t values ('rates', pg_temp.try($$select public.admin_pay_rates_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd')$$));
insert into _t values ('add_old', pg_temp.try(format('select public.admin_add_role_pay_rate_v1(%L, %L, %L, 350, %L)', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'laundry', (now() at time zone 'Asia/Manila')::date + 365, 'zz r5 next rate')));
reset role;
select ok((select v ->> 'ok' = 'true' and v ->> 'role' = 'supplies' and v ->> 'payee_name' = 'Zz Supplies'
                  and v -> 'sessions' @> jsonb_build_array(jsonb_build_object('type', 'supplies')) from _t where k = 'cand'), 'a supplies account gets its runs under its registered name');
select ok((select v ->> 'ok' = 'true' and v -> 'lines' -> 0 ->> 'kind' = 'supplies' from _t where k = 'req'), 'its request carries a supplies line');
select ok((select v ->> 'ok' = 'true' and v -> 'payee_name' = 'null'::jsonb from _t where k = 'cand_noname'), 'no registered name: payee_name null, never a role word');
select ok((select v ->> 'ok' = 'true' and v ->> 'role' = 'supplies' and v ->> 'payee_name' = 'Zz Old Value' from _t where k = 'cand_old'), 'the old value laundry asks the same way');
select ok((select v -> 'roles' -> 'supplies' ? 'in_force' and v -> 'roles' -> 'laundry' = v -> 'roles' -> 'supplies' from _t where k = 'rates'), 'admin rates: roles.supplies, laundry the same object');
select ok((select v ->> 'ok' = 'true' and v ->> 'role' = 'supplies' from _t where k = 'add_old')
      and exists (select 1 from public.staff_role_pay_rates r where r.id = (select (v ->> 'id')::uuid from _t where k = 'add_old') and r.role = 'supplies'),
          'a rate given for laundry is stored for supplies');

-- 33-38 names: registered names only, never a role word
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('names', pg_temp.try('select public.staff_names_v2()'));
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('names_s', pg_temp.try('select public.staff_names_v2()'));
reset role;
select ok((select v -> 'people' @> jsonb_build_array(jsonb_build_object('user_id', pg_temp.id('01'), 'role', 'supplies', 'display_name', 'Zz Supplies', 'needs_name', false),
                                                     jsonb_build_object('user_id', pg_temp.id('02'), 'role', 'supplies', 'display_name', 'Zz Old Value', 'needs_name', false)) from _t where k = 'names'),
          'people: both supplies accounts, role written supplies, their registered names');
select ok((select v -> 'people' @> jsonb_build_array(jsonb_build_object('user_id', pg_temp.id('03'), 'role', 'supplies', 'display_name', null, 'needs_name', true)) from _t where k = 'names'),
          'no registered name: display_name null and needs_name true');
select ok((select (v -> 'by_role' -> 'supplies') @> '["Zz Supplies", "Zz Old Value"]'::jsonb and v -> 'by_role' -> 'laundry' = v -> 'by_role' -> 'supplies'
                  and not (v -> 'by_role' -> 'supplies') @> '[null]'::jsonb from _t where k = 'names'), 'by_role.supplies lists the registered names only; laundry is the same list');
select ok((select not exists (select 1 from jsonb_array_elements(v -> 'people') p
                               where p ->> 'display_name' in ('Owner', 'Admin', 'Finance', 'Inspector', 'Cleaner', 'Supplies', 'Laundry', 'Maintenance', 'Staff')) from _t where k = 'names'),
          'no person is named by a role word');
select ok((select v ->> 'ok' = 'true' from _t where k = 'names_s'), 'a supplies account reads the names');
select ok(public.staff_display_name_v1(pg_temp.id('03')) is null and public.staff_display_name_v1(pg_temp.id('01')) = 'Zz Supplies', 'staff_display_name_v1: the registered name or null');

-- 39-40 who is staying: supplies reads the people of the current stay; a request names its side as supplies
-- the stay sits in a synthetic house: in the real one, production's own bookings may already be the current and the next stay (rehearsal copy)
insert into public.properties(id, name, is_active) values (pg_temp.id('b2'), 'Zz R5S House', true);
insert into public.staff_property_access(user_id, property_id) values (pg_temp.id('01'), pg_temp.id('b2'));
insert into public.calendar_events(id, property_id, uid, source, checkin_date, checkout_date, guest_name, status) values
  (pg_temp.id('e3'), pg_temp.id('b2'), 'zz-r5s-3', 'airbnb', (now() at time zone 'Asia/Manila')::date, (now() at time zone 'Asia/Manila')::date + 2, 'Zz Ana Reyes', 'confirmed');
select pg_temp.as_user(pg_temp.id('01'));
insert into _t values ('people', pg_temp.try($$select public.staff_stay_people_v1('zz-r5s-3')$$));
insert into _t values ('ireq', pg_temp.try(format($$select public.item_request_create_v1(%L, 'zz-r5s-1', '[{"item_id": null, "name": "Zz Mop", "qty": 1}]'::jsonb, null)$$, '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd')));
reset role;
select is((select v ->> 'ok' from _t where k = 'people'), 'true', 'a supplies account reads who is staying');
select ok((select r.requester_role = 'supplies' from public.item_requests r where r.id = (select (v ->> 'request_id')::uuid from _t where k = 'ireq'))
      and (select s.push_title = 'Extra items requested: supplies' and s.audience_roles = array['owner', 'admin', 'cleaner', 'inspector'] from public.supply_reminders s
            where s.kind = 'item_request_new' and s.request_id = (select (v ->> 'request_id')::uuid from _t where k = 'ireq')),
          'a supplies request is stored as supplies and pushed to owners, admins and the cleaner side as "Extra items requested: supplies"');

select * from finish();
rollback;
