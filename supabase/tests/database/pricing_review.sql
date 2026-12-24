-- pricing_part_two_20270205: the monthly review of the figures behind the prices. MADE-UP house and figures only; every expected number is worked by hand beside it. Inside begin/rollback.
-- m(k) = a day in the k-th month back from today, so the last three full months are m(3), m(2), m(1).
begin;
select plan(29);
create function pg_temp.p() returns uuid language sql immutable as $$ select 'e9500000-0000-4000-8000-0000000000a1'::uuid $$;
create function pg_temp.m(k int, d int default 10) returns date language sql stable as $$ select (date_trunc('month', public.manila_today()) - make_interval(months => k))::date + d - 1 $$;
create function pg_temp.as_user(u text) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated', 'aal', 'aal2', 'app_metadata', json_build_object('role', 'owner'), 'iat', extract(epoch from now())::bigint)::text, true), set_config('role', 'authenticated', true); $$;
create function pg_temp.rv() returns jsonb language sql stable as $$ select public._pricing_review_v1(pg_temp.p()) $$;
create function pg_temp.line() returns text language sql stable as $$ -- the whole list in one line
  select (r ->> 'state') || coalesce(' | ' || (select string_agg((x ->> 'k') || ' ' || (x ->> 'from') || '>' || (x ->> 'to') || case when (x ->> 'big')::boolean then '!' else '' end, ', ') from jsonb_array_elements(r -> 'figures') x), '')
      || coalesce(' | ' || (select string_agg((x ->> 'k') || ' ' || (x ->> 'n'), ', ') from jsonb_array_elements(r -> 'missing') x), '') from pg_temp.rv() r $$;

select ok(not has_function_privilege('anon', 'public.pricing_review_v1(uuid)', 'execute') and not has_function_privilege('anon', 'public.pricing_review_save_v1(jsonb,uuid)', 'execute') and not has_function_privilege('authenticated', 'public._pricing_review_v1(uuid)', 'execute'), 'signed-in people only, and the working-out is internal');
select ok((select bool_and(p.prosecdef and p.proconfig = array['search_path=""']) from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname in ('_pricing_review_v1', 'pricing_review_v1', 'pricing_review_save_v1')), 'security definer with an empty search_path');

insert into public.properties(id, name, is_active) values (pg_temp.p(), 'Synthetic Review', true);
insert into auth.users(id) values ('e9600000-0000-4000-8000-0000000000a1'), ('e9600000-0000-4000-8000-0000000000a2');
insert into public.staff_access_profiles(user_id, role) values ('e9600000-0000-4000-8000-0000000000a1', 'owner'), ('e9600000-0000-4000-8000-0000000000a2', 'cleaner');
insert into public.staff_property_access(user_id, property_id) values ('e9600000-0000-4000-8000-0000000000a2', pg_temp.p());
delete from public.app_settings where key = 'airbnb_price';
insert into public.cleaner_rate_schedule(property_id, effective_from, regular_rate, general_rate, transport_rate) values (pg_temp.p(), pg_temp.m(9), 450, 900, 90); -- 540 a stay
insert into public.inventory_items(property_id, name, category, unit, is_active, is_consumable, consumption_per_booking, unit_cost) values (pg_temp.p(), 'Zz soap', 'consumables', 'pc', true, true, 1, 115);
-- three months of bills: power and water 3 each, internet 2, Netflix 3
insert into public.transactions(property_id, txn_type, category, status, source, transaction_date, gross_amount, payee_name)
  select pg_temp.p(), 'expense', c, 'confirmed', 'manual', pg_temp.m(k), 500, 'Zz bill' from generate_series(1, 3) k, unnest(array['utilities', 'utilities', 'internet', 'subscription']) c where not (c = 'internet' and k = 3);
-- six cleanings at 600 and a deep clean at 1,500: the middle one is 600. One of 2,000 that nobody confirmed, and one before the three months
insert into public.transactions(property_id, txn_type, category, status, source, transaction_date, gross_amount, payee_name) select pg_temp.p(), 'expense', 'cleaning', 'confirmed', 'manual', pg_temp.m(1 + k % 3, 5 + k), 600, 'Zz clean' from generate_series(0, 5) k;
insert into public.transactions(property_id, txn_type, category, status, source, transaction_date, gross_amount, payee_name) values (pg_temp.p(), 'expense', 'cleaning', 'confirmed', 'manual', pg_temp.m(1, 20), 1500, 'Zz deep'),
  (pg_temp.p(), 'expense', 'cleaning', 'pending_review', 'manual', pg_temp.m(1, 21), 2000, 'Zz open'), (pg_temp.p(), 'expense', 'cleaning', 'confirmed', 'manual', pg_temp.m(4), 100, 'Zz old');

select is(pg_temp.line(), 'todo | clean 540>600 | internet 1', 'a cleaning that costs 600 and not 540, and one internet bill not on record; supplies follow the stock list by themselves');
select is(pg_temp.rv() #> '{missing,0,months}', jsonb_build_array(pg_temp.m(3, 1)), 'and it names the month');
select is((pg_temp.rv() ->> 'from')::date || ' ' || (pg_temp.rv() ->> 'to') || ' ' || (pg_temp.rv() ->> 'next'), pg_temp.m(3, 1) || ' ' || (pg_temp.m(0, 1) - 1) || ' ' || (pg_temp.m(0, 1) + interval '1 month')::date, 'the last three full months; the next review is on the 1st');

select pg_temp.as_user('e9600000-0000-4000-8000-0000000000a2');
select is(public.pricing_review_v1(pg_temp.p()) ->> 'outcome', 'denied', 'a cleaner does not see it');
select throws_ok($$select public.pricing_review_save_v1('{"undo": true}', pg_temp.p())$$, '42501', 'pricing review denied', 'or answer it');
select pg_temp.as_user('e9600000-0000-4000-8000-0000000000a1');
select is(public.price_advisor_settings_save_v1(pg_temp.p(), '{"sup":"100","keep":"9000"}') ->> 'sup', '100', 'the owner types 100 for supplies');
select is((public.pricing_review_v1(pg_temp.p()) -> 'figures' -> 0) - 'big', '{"k": "sup", "from": 100, "to": 115}'::jsonb, 'the stock list says 115 now');

-- nothing is taken on trust from the screen
select is(public.pricing_review_save_v1('{"use": {"sup": 120}}', pg_temp.p()) ->> 'outcome', 'changed', 'an amount that is not today''s is not saved');
select is(public.pricing_review_save_v1('{"use": {"power": 1}}', pg_temp.p()) ->> 'outcome', 'changed', 'nor a figure that is not on the list');
select is((select string_agg(public.pricing_review_save_v1(x::jsonb, pg_temp.p()) ->> 'outcome', ' ') from unnest(array['[]', '{}', '{"use": {}}', '{"use": {"sup": 115}, "keep": {"clean": 600}}', '{"none": []}', '{"lo": 1}']) x), 'invalid_input invalid_input invalid_input invalid_input invalid_input invalid_input', 'one answer at a time, in a shape it knows');
select is(public.pricing_review_save_v1('{"undo": true}', pg_temp.p()) ->> 'outcome', 'already', 'nothing to undo yet');

-- keep one, use the other
select is(public.pricing_review_save_v1('{"keep": {"sup": 115}}', pg_temp.p()) ->> 'ok', 'true', 'supplies stay at 100');
select is(public.pricing_review_save_v1('{"use": {"clean": 600}}', pg_temp.p()) -> 'settings', '{"sup": "100", "keep": "9000", "clean": "600"}'::jsonb, 'cleaning and transport go to 600');
reset role;
select is(pg_temp.line(), 'todo | internet 1', 'only the bill is left');
select is((public.advisor_costs_v1(pg_temp.p()) ->> 'clean')::numeric + (public.advisor_costs_v1(pg_temp.p()) ->> 'transport')::numeric, 600::numeric, 'every cost of a stay counts 600');
select is((select regular_rate from public.cleaner_rate_schedule where property_id = pg_temp.p()), 450::numeric, 'what the cleaner is paid is not touched');
select pg_temp.as_user('e9600000-0000-4000-8000-0000000000a1');
select is(public.price_advisor_settings_save_v1(pg_temp.p(), '{"keep":"9500"}'), '{"sup": "100", "keep": "9500", "clean": "600"}'::jsonb, 'a phone that saves its own boxes does not wipe it');
select is(public.pricing_review_save_v1('{"none": ["internet"]}', pg_temp.p()) #>> '{review,state}', 'done', 'no bill that month: done');
select is((public.pricing_review_save_v1('{"undo": true}', pg_temp.p()) #> '{review,missing,0,n}')::int, 1, 'undo puts the last answer back, and only that one');
select is(public.pricing_review_save_v1('{"none": ["internet"]}', pg_temp.p()) #>> '{review,state}', 'done', 'answered again');
reset role;

-- done for this month, whatever moves; asked again after the 1st
update public.inventory_items set unit_cost = 180 where property_id = pg_temp.p();
select is(pg_temp.line(), 'done', 'nothing new until the 1st');
update public.price_advisor_settings set review = jsonb_set(review, '{done}', '"2020-01"') where property_id = pg_temp.p();
select is(pg_temp.line(), 'todo | sup 100>180!', 'the next month: supplies moved again, by more than a third; the bill he answered stays away');
update public.inventory_items set unit_cost = 120 where property_id = pg_temp.p();
select is(pg_temp.line(), 'done', '120 is still the 115 he said no to');
update public.price_advisor_settings set settings = settings - 'sup', review = '{}' where property_id = pg_temp.p();
insert into public.inventory_items(property_id, name, category, unit, is_active, is_consumable, consumption_per_booking) values (pg_temp.p(), 'Zz tea', 'consumables', 'pc', true, true, 2);
insert into public.app_settings(key, value) values ('airbnb_price', jsonb_build_object('night', 1840, 'seen', public.manila_today() - 31));
select is(pg_temp.line(), 'todo | internet 1, prices 1, site 1', 'a supply without a price, and an Airbnb price seen 31 days ago');
update public.transactions set transaction_date = pg_temp.m(1, 25) where property_id = pg_temp.p() and category = 'internet';
select is(pg_temp.rv() #> '{missing,0,months}', '[]'::jsonb, 'two bills paid in one month: one is missing, but nobody can say which, so no month is named');
insert into public.transactions(property_id, txn_type, category, status, source, transaction_date, gross_amount, payee_name) values (pg_temp.p(), 'expense', 'internet', 'confirmed', 'manual', public.manila_today(), 1500, 'Zz late bill');
select is(pg_temp.line(), 'todo | prices 1, site 1', 'a bill paid today is no longer missing');
select ok((select count(*) >= 4 from public.booking_lifecycle_events where property_id = pg_temp.p() and event_type = 'pricing_settings_saved' and reason like 'Monthly review: %'), 'each answer is in the history');

select * from finish();
rollback;
