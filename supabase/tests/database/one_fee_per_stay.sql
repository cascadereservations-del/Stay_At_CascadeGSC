-- One cleaning fee per stay (migration 20270129000200). Made-up people and dates only; everything rolls back.
begin;
select plan(21);
grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;
create temp table _t(k text primary key, v jsonb);
grant all on _t to public;
create function pg_temp.as_user(p_uid uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated', 'aal', 'aal2', 'iat', 1790000000)::text, true),
         set_config('role', 'authenticated', true);
$$;
create function pg_temp.report(p_n int, p_day int, p_type text, p_who int default 1) returns numeric language sql as $$
  insert into public.cleaning_sessions(id, submission_id, property_id, cleaner_name, checkin_date, checkout_date, cleaning_type, submitted_by_user_id)
  values (('c9f00000-0000-4000-8000-0000000001' || lpad(p_n::text, 2, '0'))::uuid, 'zz-fee-' || p_n, '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Zzdemo',
          current_date - 60, current_date - p_day, p_type, ('c9f00000-0000-4000-8000-0000000000a' || p_who)::uuid) returning fee_amount;
$$;
insert into auth.users(id, email) values ('c9f00000-0000-4000-8000-0000000000a1', 'zz-fee-one@example.com'), ('c9f00000-0000-4000-8000-0000000000a2', 'zz-fee-two@example.com'), ('c9f00000-0000-4000-8000-0000000000a3', 'zz-fee-admin@example.com');
insert into public.staff_access_profiles(user_id, role) values ('c9f00000-0000-4000-8000-0000000000a1', 'cleaner'), ('c9f00000-0000-4000-8000-0000000000a2', 'cleaner'), ('c9f00000-0000-4000-8000-0000000000a3', 'admin');
insert into public.properties(id, name, is_active) values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Cascade Hideaway', true) on conflict (id) do nothing;
insert into public.staff_property_access(user_id, property_id) select ('c9f00000-0000-4000-8000-0000000000a' || n)::uuid, '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' from generate_series(1, 3) n;
insert into public.cleaner_rate_schedule(property_id, effective_from, regular_rate, general_rate, note) select '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', date '1900-01-01', 250, 250, 'zz baseline'
 where not exists (select 1 from public.cleaner_rate_schedule where property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' and effective_from <= current_date - 60);
-- real rows of a backup out of the way, inside this transaction only
update public.cleaning_sessions set cleaning_type = 'mid_stay', submitted_by_user_id = null where property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';

-- day 6 is only a blocked period; day 9 is a guest stay that a block also ends on
update public.calendar_events set status = 'cancelled' where property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' and checkout_date between current_date - 13 and current_date - 5;
insert into public.calendar_events(property_id, uid, source, status, guest_name, checkin_date, checkout_date) values
  ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-fee-block', 'airbnb', 'blocked', null, current_date - 12, current_date - 6),
  ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-fee-block9', 'airbnb', 'blocked', null, current_date - 10, current_date - 9),
  ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'zz-fee-stay9', 'airbnb', 'confirmed', 'Zzguest Demo', current_date - 11, current_date - 9);

-- two reports from before the rule: both keep their fee
alter table public.cleaning_sessions disable trigger cleaning_sessions_one_fee;
select pg_temp.report(1, 40, 'turnover'), pg_temp.report(2, 40, 'turnover');
alter table public.cleaning_sessions enable trigger cleaning_sessions_one_fee;

select is(pg_temp.report(3, 9, 'turnover'), null::numeric, 'the first report of a stay earns its fee');
select is(pg_temp.report(4, 9, 'turnover'), 0::numeric, 'a second report for the same stay is saved with no fee');
select is(pg_temp.report(5, 9, 'turnover', 2), 0::numeric, 'also when someone else sends it');
select is(pg_temp.report(6, 9, 'mid_stay'), null::numeric, 'a mid-stay clean of the same stay earns its own');
select is(pg_temp.report(7, 9, 'mid_stay'), null::numeric, 'a second mid-stay clean earns its own, as before');
select is(pg_temp.report(8, 9, 'deep_clean'), null::numeric, 'a deep clean is priced as before');
select is(pg_temp.report(9, 9, 'emergency'), null::numeric, 'an emergency visit is priced as before');
select is(pg_temp.report(10, 8, 'turnover'), null::numeric, 'another stay earns its own fee');
select is(pg_temp.report(11, 7, 'mid_stay'), null::numeric, 'a mid-stay clean comes first');
select is(pg_temp.report(12, 7, 'turnover'), null::numeric, 'and the check-out clean after it still earns the stay''s fee');
insert into public.cleaning_sessions(id, submission_id, property_id, cleaner_name, cleaning_type, submitted_by_user_id)
values ('c9f00000-0000-4000-8000-000000000113', 'zz-fee-13', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Zzdemo', 'turnover', 'c9f00000-0000-4000-8000-0000000000a1');
select is((select fee_amount from public.cleaning_sessions where submission_id = 'zz-fee-13'), null::numeric, 'a report with no check-out date earns as before');
select is(pg_temp.report(14, 6, 'turnover'), null::numeric, 'a blocked period cleaned once');
select is(pg_temp.report(15, 6, 'turnover'), null::numeric, 'and again on another day: each clean earns, as before');
insert into public.cleaning_expense_claims(id, property_id, cleaning_session_id, submitted_by_user_id, expense_date, description, amount, status)
values ('c9f00000-0000-4000-8000-0000000000c1', '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'c9f00000-0000-4000-8000-000000000104', 'c9f00000-0000-4000-8000-0000000000a1', current_date - 9, 'Zz bleach', 120, 'approved');

select pg_temp.as_user('c9f00000-0000-4000-8000-0000000000a1');
insert into _t select 'cand', public.staff_pay_candidates_v1();
insert into _t select 'dup', public.staff_pay_request_create_v2('[{"id":"c9f00000-0000-4000-8000-000000000104"}]', '{}', '[]', '[]', 'zz-fee-key-dup');
insert into _t select 'req', public.staff_pay_request_create_v2('[{"id":"c9f00000-0000-4000-8000-000000000103"}]', '{c9f00000-0000-4000-8000-0000000000c1}', '[]', '[]', 'zz-fee-key-req');
select pg_temp.as_user('c9f00000-0000-4000-8000-0000000000a3');
insert into _t select 'admin', public.staff_pay_admin_list_v1();
insert into _t select 'adup', public.staff_pay_admin_create_v2('c9f00000-0000-4000-8000-0000000000a1', '[{"id":"c9f00000-0000-4000-8000-000000000104"}]', '{}', '[]', 'zz-fee-key-adm');
reset role;
select is((select array_agg(right(x ->> 'id', 2) order by x ->> 'id') from _t, jsonb_array_elements(v -> 'sessions') x where k = 'cand'), array['01','02','03','06','07','08','09','10','11','12','13','14','15'],
  'her unpaid work: every report but the second one of the stay, and both reports from before the rule');
select is((select v ->> 'reason' from _t where k = 'dup'), 'session_taken', 'she can''t ask pay for the second report');
select is((select v ->> 'reason' from _t where k = 'adup'), 'session_taken', 'nor can an admin make a request for it');
select is((select array_agg(l ->> 'kind' order by l ->> 'kind') from _t, jsonb_array_elements(v -> 'lines') l where k = 'req'), array['claim','clean'], 'the fee and an approved expense go in one request, each on its own line');
select is((select (v ->> 'total')::numeric from _t where k = 'req'), (select sum((l ->> 'amount')::numeric) from _t, jsonb_array_elements(v -> 'lines') l where k = 'req'), 'and the total is the sum of the lines');
select ok(not exists (select 1 from _t, jsonb_array_elements(v -> 'unrequested') u, jsonb_array_elements(u -> 'sessions') x where k = 'admin' and x ->> 'id' in ('c9f00000-0000-4000-8000-000000000104', 'c9f00000-0000-4000-8000-000000000105')),
  'the admin''s unpaid work leaves the second reports out');
select ok((select bool_or(x ->> 'id' = 'c9f00000-0000-4000-8000-000000000110') from _t, jsonb_array_elements(v -> 'unrequested') u, jsonb_array_elements(u -> 'sessions') x where k = 'admin'), 'and keeps the others');
select is((select count(*)::int from public.cleaning_sessions where submission_id like 'zz-fee-%'), 15, 'every report was saved');
select * from finish();
rollback;
