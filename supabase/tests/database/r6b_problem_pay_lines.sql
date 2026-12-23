-- r6 set B (migration 20270129000400): Report a problem from the Staff app becomes an open work order that Needs you lists (tasks_list_v1), and the two pay
-- reads give each request line what it pays: transport, the receipt and, for a cleaning fee, the stay's check-in and check-out.
-- The staff pay functions are fixed to the Cascade property, so the fixtures use it (uuids e6000400-..., names "Zz ..."). Every check is scoped to them.
-- Everything rolls back.
--   staff 01 cleaner (named), 02 admin, 03 supplies (no registered name), 04 finance, 05 no staff profile.
--   stays: 12 to 15 Oct (confirmed; a cancelled one also checks out 15 Oct), 22 to 25 Oct (confirmed), and the next guest 20 Jan 2099.
--   reports: s1 turnover out 15 Oct (no check-in typed), s2 mid-stay 18 Oct (report's own stay 13 to 20 Oct, no booking ends 20 Oct).
--   request q1 waiting: clean s1 with transport, mid-stay s2, a receipt claim, paid ahead 25 Oct, a supplies run.
begin;
select plan(30);

grant usage on schema public, auth, storage to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;
grant execute on function public.current_staff_authorized(text, uuid) to authenticated, service_role;

create function pg_temp.as_user(p_uid uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated', 'aal', 'aal1', 'iat', extract(epoch from now())::bigint - 60)::text, true),
         set_config('role', 'authenticated', true);
$$;
create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('e6000400-0000-4000-8000-0000000000' || p)::uuid $$;
grant execute on function pg_temp.as_user(uuid), pg_temp.id(text) to public;
create temp table _t(k text primary key, v jsonb);
grant all on _t to public;

-- 1-2 shape and grants
select ok((select has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('anon', p.oid, 'execute') and p.prosecdef
                  and p.proconfig @> array['search_path=""']
             from pg_proc p where p.oid = to_regprocedure('public.staff_problem_report_v1(uuid,text,boolean,text,text)')),
          'staff_problem_report_v1: authenticated only, security definer, empty search_path');
select ok((select not has_function_privilege('authenticated', p.oid, 'execute') and not has_function_privilege('anon', p.oid, 'execute')
             from pg_proc p where p.oid = to_regprocedure('public.r6b_pay_line_stay_v1(uuid,jsonb)')),
          'the stay helper has no client grant');

-- fixtures
-- A rehearsal runs this suite on a restored copy of production (Dec 23 2026: a real report on a fixture's check-out date took the fixture's fee under the one-fee-per-stay
-- rule, and a real stay ending on a fixture's date became that line's stay). Before the fixtures, make the copy's own rows inert, inside this transaction (rolled back):
-- real stays cancelled, real check-out reports marked mid-stay (so none is a second report for a fixture's stay), real open pay requests cancelled. A fresh test database has none.
update public.calendar_events set status = 'cancelled' where property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' and status <> 'cancelled' and coalesce(uid, '') not like 'zz-%';
update public.cleaning_sessions set cleaning_type = 'mid_stay' where property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' and coalesce(cleaning_type, 'turnover') in ('turnover', 'checkout') and coalesce(submission_id, '') not like 'zz-%';
update public.staff_pay_requests set status = 'cancelled', cancelled_at = now() where status in ('requested', 'paying') and coalesce(idempotency_key, '') not like 'zz-%';

insert into auth.users(id, email, raw_user_meta_data) values
  (pg_temp.id('01'), 'zz-r6b-01@example.com', '{"display_name": "Zz Cleaner"}'), (pg_temp.id('02'), 'zz-r6b-02@example.com', '{"display_name": "Zz Admin"}'),
  (pg_temp.id('03'), 'zz-r6b-03@example.com', '{}'), (pg_temp.id('04'), 'zz-r6b-04@example.com', '{"display_name": "Zz Finance"}'),
  (pg_temp.id('05'), 'zz-r6b-05@example.com', '{}');
insert into public.properties(id, name, is_active) values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Cascade Hideaway', true) on conflict (id) do nothing;
insert into public.staff_access_profiles(user_id, role) values (pg_temp.id('01'), 'cleaner'), (pg_temp.id('02'), 'admin'), (pg_temp.id('03'), 'supplies'), (pg_temp.id('04'), 'finance');
insert into public.staff_property_access(user_id, property_id) select pg_temp.id(u), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' from unnest(array['01', '02', '03', '04']) u;
insert into public.calendar_events(property_id, uid, source, checkin_date, checkout_date, guest_name, status) values
  ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-r6b-stay-1', 'direct', date '2026-10-12', date '2026-10-15', 'Zz Ana Reyes', 'confirmed'),
  ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-r6b-stay-x', 'airbnb', date '2026-10-14', date '2026-10-15', 'Zz Gone', 'cancelled'),
  ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-r6b-stay-2', 'airbnb', date '2026-10-22', date '2026-10-25', 'Zz Ben', 'confirmed'),
  ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-r6b-stay-9', 'airbnb', date '2099-01-20', date '2099-01-22', 'Zz Next Guest', 'confirmed');
-- nothing else on the test database may come before the 2099 stay
delete from public.calendar_events where property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' and status = 'confirmed' and checkin_date >= public.manila_today() and uid <> 'zz-r6b-stay-9';

-- 3-8 who may report, and what is refused
select pg_temp.as_user(pg_temp.id('05'));
select is(public.staff_problem_report_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Fan is noisy', false, null, 'zz-r6b-key-0000000005') ->> 'reason', 'not_authorized',
          'an account with no staff profile is refused');
select pg_temp.as_user(pg_temp.id('04'));
select is(public.staff_problem_report_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Fan is noisy', false, null, 'zz-r6b-key-0000000004') ->> 'reason', 'not_authorized',
          'finance does not report problems');
select pg_temp.as_user(pg_temp.id('01'));
select is(public.staff_problem_report_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', '  ab  ', false, null, 'zz-r6b-key-0000000001') ->> 'reason', 'bad_text',
          'fewer than 3 characters is refused');
select is(public.staff_problem_report_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Fan is noisy', false, null, 'short') ->> 'reason', 'bad_key',
          'a missing or short key is refused');
select is(public.staff_problem_report_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Fan is noisy', false,
                                         '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd/' || pg_temp.id('02') || '/x/fan.jpg', 'zz-r6b-key-0000000001') ->> 'reason', 'bad_photo_path',
          'a photo from another account''s folder is refused');
select is(public.staff_problem_report_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Fan is noisy', false,
                                         '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd/' || pg_temp.id('01') || '/../x.jpg', 'zz-r6b-key-0000000001') ->> 'reason', 'bad_photo_path',
          'a path that climbs out of the folder is refused');

-- 9-15 a cleaner reports a problem that blocks the next guest, with a photo
insert into _t values ('p1', public.staff_problem_report_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', E'Bathroom fan is very noisy\n  and smells burnt', true,
                                                            '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd/' || pg_temp.id('01') || '/sub-1/a1b2-fan.jpg', 'zz-r6b-key-0000000001'));
insert into _t values ('p1again', public.staff_problem_report_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Bathroom fan is very noisy', true, null, 'zz-r6b-key-0000000001'));
reset role;
select is((select jsonb_build_object('ok', v -> 'ok', 'created', v -> 'created', 'blocks', v -> 'blocks_arrival', 'reporter', v -> 'reporter', 'title', v -> 'title',
                                     'next_guest', v -> 'next_guest', 'next_checkin', v -> 'next_checkin') from _t where k = 'p1'),
          '{"ok": true, "created": true, "blocks": true, "reporter": "Zz Cleaner", "title": "Bathroom fan is very noisy and smells burnt", "next_guest": "Zz", "next_checkin": "2099-01-20"}'::jsonb,
          'saved: the registered name, the title on one line, the next guest''s first name and check-in for the team post');
select is((select v ->> 'photo_path' from _t where k = 'p1'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd/' || pg_temp.id('01') || '/sub-1/a1b2-fan.jpg', 'the photo path comes back');
select ok((select w.source_kind = 'cleaning_issue' and w.status = 'open' and w.priority = 'urgent' and w.blocks_arrival and w.created_by = pg_temp.id('01')
                  and (w.due_at at time zone 'Asia/Manila')::date = public.manila_today()
                  and w.evidence = jsonb_build_array(jsonb_build_object('kind', 'photo', 'bucket', 'cleaning-photos', 'path', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd/' || pg_temp.id('01') || '/sub-1/a1b2-fan.jpg'))
             from public.work_orders w, _t where k = 'p1' and w.id = (v ->> 'id')::uuid),
          'the work order: a cleaning issue, open, urgent, blocks the arrival, due today, by the cleaner, the photo kept');
select ok((select w.description like 'Reported in the Staff app by Zz Cleaner on % Blocks the next guest: Bathroom fan is very noisy' || E'\n' || '  and smells burnt'
             from public.work_orders w, _t where k = 'p1' and w.id = (v ->> 'id')::uuid), 'the description keeps every word and says who and that it blocks');
select ok((select a.v ->> 'id' = b.v ->> 'id' and b.v ->> 'created' = 'false' from _t a, _t b where a.k = 'p1' and b.k = 'p1again'), 'the same key again: the same work order, not created twice');
select is((select count(*)::int from public.work_orders where created_by = pg_temp.id('01')), 1, 'one work order for one problem');

-- supplies: no registered name, does not block
select pg_temp.as_user(pg_temp.id('03'));
insert into _t values ('p2', public.staff_problem_report_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Dryer will not start', false, null, 'zz-r6b-key-0000000003'));
reset role;
select ok((select v ->> 'reporter' = 'Supplies' and v ->> 'blocks_arrival' = 'false' and v -> 'photo_path' = 'null'::jsonb
                  and (select w.priority = 'high' and not w.blocks_arrival and w.evidence = '[]'::jsonb from public.work_orders w where w.id = (v ->> 'id')::uuid)
             from _t where k = 'p2'), 'supplies may report; no name registered: the role word; not blocking: high, no photo');

-- 16-18 Needs you: tasks_list_v1 lists both for the admin (the blocking one as blocks_arrival, both due today)
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('tasks', public.tasks_list_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', false));
reset role;
select is((select jsonb_agg(jsonb_build_object('kind', t -> 'kind', 'status', t -> 'status', 'blocks', t -> 'blocks_arrival') order by t ->> 'title')
             from _t, jsonb_array_elements(v -> 'tasks') t
            where k = 'tasks' and t ->> 'id' in (select x.v ->> 'id' from _t x where x.k in ('p1', 'p2'))),
          '[{"kind": "cleaning_issue", "status": "open", "blocks": true}, {"kind": "cleaning_issue", "status": "open", "blocks": false}]'::jsonb,
          'Needs you reads both through tasks_list_v1: open cleaning issues, the first one blocks the arrival');
select ok((select bool_and((t ->> 'due_at')::timestamptz at time zone 'Asia/Manila' < (public.manila_today() + 1)::timestamp)
             from _t, jsonb_array_elements(v -> 'tasks') t where k = 'tasks' and t ->> 'id' in (select x.v ->> 'id' from _t x where x.k in ('p1', 'p2'))),
          'both are due today, so Needs you shows them now');
select pg_temp.as_user(pg_temp.id('01'));
select ok((select count(*) >= 2 from jsonb_array_elements(public.tasks_list_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', false) -> 'tasks') t
            where t ->> 'id' in (select x.v ->> 'id' from _t x where x.k in ('p1', 'p2'))), 'the cleaner sees them on Tasks too, as other cleaning issues');
reset role;

-- pay fixtures
insert into public.cleaning_sessions(id, submission_id, property_id, cleaner_name, checkin_date, checkout_date, cleaning_type, last_guest_name, submitted_by_user_id) values
  (pg_temp.id('51'), 'zz-r6b-s1', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Zz Cleaner', null, date '2026-10-15', 'turnover', 'Zz Ana', pg_temp.id('01')),
  (pg_temp.id('52'), 'zz-r6b-s2', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Zz Cleaner', date '2026-10-13', date '2026-10-20', 'mid_stay', 'Zz Cy', pg_temp.id('01'));
insert into public.cleaning_expense_claims(id, property_id, cleaning_session_id, submitted_by_user_id, expense_date, description, amount, status, receipt_path) values
  (pg_temp.id('c1'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', pg_temp.id('51'), pg_temp.id('01'), date '2026-10-15', 'Dish soap', 75, 'approved',
   '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd/' || pg_temp.id('01') || '/sub-2/soap.jpg');
insert into public.staff_pay_requests(id, property_id, payee_user_id, payee_name, idempotency_key, status, lines, total_amount, created_at) values
  (pg_temp.id('a1'), '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', pg_temp.id('01'), 'Zz Cleaner', 'zz-r6b-q1-key', 'requested',
   jsonb_build_array(
     jsonb_build_object('kind', 'clean', 'session_id', pg_temp.id('51')::text, 'date', '2026-10-15', 'type', 'turnover', 'base', 500, 'transport', 75, 'amount', 575, 'guest', 'Zz'),
     jsonb_build_object('kind', 'clean', 'session_id', pg_temp.id('52')::text, 'date', '2026-10-18', 'type', 'mid_stay', 'base', 500, 'transport', 0, 'amount', 500),
     jsonb_build_object('kind', 'claim', 'claim_id', pg_temp.id('c1')::text, 'date', '2026-10-15', 'description', 'Dish soap', 'amount', 75, 'receipt', true),
     jsonb_build_object('kind', 'advance', 'checkout_date', '2026-10-25', 'date', '2026-10-25', 'type', 'turnover', 'base', 500, 'transport', 0, 'amount', 500, 'guest', 'Zz'),
     jsonb_build_object('kind', 'supplies', 'date', '2026-10-16', 'amount', 150)),
   1800, now() - interval '1 hour');

-- 19-20 still owner, admin and finance only
select pg_temp.as_user(pg_temp.id('01'));
select is(public.staff_pay_admin_list_v1() ->> 'reason', 'not_authorized', 'pay list: a cleaner is still refused');
select is(public.staff_pay_history_v1(null) ->> 'reason', 'not_authorized', 'pay history: a cleaner is still refused');
select pg_temp.as_user(pg_temp.id('02'));
insert into _t select 'list', r from jsonb_array_elements(public.staff_pay_admin_list_v1() -> 'requests') r where r ->> 'id' = pg_temp.id('a1')::text;
insert into _t select 'hist', r from jsonb_array_elements(public.staff_pay_history_v1(null) -> 'open') r where r ->> 'id' = pg_temp.id('a1')::text;
reset role;

-- 21-26 the list: every old key, and what each line pays
select ok((select bool_and(l ? 'kind' and l ? 'date' and l ? 'type' and l ? 'description' and l ? 'amount' and l ? 'guest' and l ? 'checkout_date'
                           and l ? 'transport' and l ? 'receipt_path' and l ? 'checkin_date') and count(*) = 5
             from _t, jsonb_array_elements(v -> 'lines') l where k = 'list'), 'list: every line keeps its keys and gains transport, receipt_path and checkin_date');
select is((select jsonb_build_object('in', l -> 'checkin_date', 'out', l -> 'checkout_date', 'tr', l -> 'transport', 'amt', l -> 'amount')
             from _t, jsonb_array_elements(v -> 'lines') l where k = 'list' and l ->> 'type' = 'turnover' and l ->> 'kind' = 'clean'),
          '{"in": "2026-10-12", "out": "2026-10-15", "tr": 75, "amt": 575}'::jsonb,
          'a cleaning fee: the booking that checked out that day (not the cancelled one), and its transport');
select is((select jsonb_build_object('in', l -> 'checkin_date', 'out', l -> 'checkout_date')
             from _t, jsonb_array_elements(v -> 'lines') l where k = 'list' and l ->> 'type' = 'mid_stay'),
          '{"in": "2026-10-13", "out": "2026-10-20"}'::jsonb, 'no booking checks out that day: the report''s own stay');
select is((select l ->> 'receipt_path' from _t, jsonb_array_elements(v -> 'lines') l where k = 'list' and l ->> 'kind' = 'claim'),
          '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd/' || pg_temp.id('01') || '/sub-2/soap.jpg', 'a receipt line has its receipt');
select is((select jsonb_build_object('in', l -> 'checkin_date', 'out', l -> 'checkout_date')
             from _t, jsonb_array_elements(v -> 'lines') l where k = 'list' and l ->> 'kind' = 'advance'),
          '{"in": "2026-10-22", "out": "2026-10-25"}'::jsonb, 'paid ahead: the stay that checks out that day');
select is((select jsonb_build_object('in', l -> 'checkin_date', 'out', l -> 'checkout_date')
             from _t, jsonb_array_elements(v -> 'lines') l where k = 'list' and l ->> 'kind' = 'supplies'),
          '{"in": null, "out": null}'::jsonb, 'a supplies run has no stay: null');

-- 27-29 the history: the same stays, its own keys kept
select is((select jsonb_agg(jsonb_build_object('k', l -> 'kind', 'in', l -> 'checkin_date', 'out', l -> 'checkout_date') order by l ->> 'date', l ->> 'kind')
             from _t, jsonb_array_elements(v -> 'lines') l where k = 'hist'),
          '[{"k": "claim", "in": null, "out": null}, {"k": "clean", "in": "2026-10-12", "out": "2026-10-15"}, {"k": "supplies", "in": null, "out": null},
            {"k": "clean", "in": "2026-10-13", "out": "2026-10-20"}, {"k": "advance", "in": "2026-10-22", "out": "2026-10-25"}]'::jsonb,
          'history: the same stay on every line, null when there is none');
select ok((select (l ->> 'transport')::numeric = 75 from _t, jsonb_array_elements(v -> 'lines') l where k = 'hist' and l ->> 'type' = 'turnover' and l ->> 'kind' = 'clean')
          and (select l ? 'receipt_path' from _t, jsonb_array_elements(v -> 'lines') l where k = 'hist' and l ->> 'kind' = 'claim'),
          'history keeps transport and receipt_path');
select ok((select v ? 'ref' and v ? 'status' and v ? 'total' and v ? 'has_qr' and v ? 'proof_path' and (v ->> 'total')::numeric = 1800 from _t where k = 'hist'),
          'the history row keeps its shape and stored total');

-- 30 a line that does not read is a line with no stay
select is(public.r6b_pay_line_stay_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', '{"kind": "advance", "checkout_date": "2026-13-45"}'),
          '{"checkin_date": null, "checkout_date": "2026-13-45"}'::jsonb, 'a bad date gives no stay and no error');

select * from finish();
rollback;
