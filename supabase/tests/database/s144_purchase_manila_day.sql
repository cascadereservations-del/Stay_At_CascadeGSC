-- Release s144_purchase_manila_day_20261223: a purchase recorded with a null date takes the Manila day, never the session or UTC day.
-- The suite proves it at any wall-clock time: current_date follows the session TimeZone, so it first sets a zone whose date differs from the Manila date right now
-- (UTC-12 differs while Manila is before 20:00, UTC+14 from 18:00). A coalesce(p_purchased_at, current_date) body therefore fails whenever the suite runs.
-- Synthetic fixtures only (uuids e1440000-..., names "Zz S144 ..."); everything rolls back.
begin;
select plan(7);

-- baseline grants for a --no-acl rehearsal restore (idempotent, rolled back with the suite)
grant usage on schema public, auth to authenticated, service_role;
grant execute on function auth.uid(), auth.jwt(), auth.role() to authenticated, service_role;
grant execute on function public.current_staff_authorized(text, uuid) to authenticated, service_role;
do $sr$ begin if not (select rolbypassrls from pg_roles where rolname = 'service_role') then alter role service_role bypassrls; end if; end $sr$;

create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('e1440000-0000-4000-8000-0000000000' || p)::uuid $$;
grant execute on function pg_temp.id(text) to public;
create temp table _t(k text primary key, v jsonb);
grant all on _t to public;

insert into auth.users(id, email) values (pg_temp.id('01'), 'zz144-u1@example.com');
insert into public.properties(id, name, is_active) values (pg_temp.id('b1'), 'Zz S144 House', true);
insert into public.staff_access_profiles(user_id, role) values (pg_temp.id('01'), 'owner');
insert into public.inventory_items(id, property_id, name, category, unit, qty_on_hand, is_consumable, is_active, units_per_purchase, unit_cost) values
  (pg_temp.id('a1'), pg_temp.id('b1'), 'Zz S144 Rice', 'Kitchen', 'pc', 5, true, true, 1, 10),
  (pg_temp.id('a2'), pg_temp.id('b1'), 'Zz S144 Oil', 'Kitchen', 'pc', 5, true, true, 1, 40);

select set_config('TimeZone', case when extract(hour from now() at time zone 'Asia/Manila') < 20 then 'Etc/GMT+12' else 'Pacific/Kiritimati' end, true);
select ok(current_date <> public.manila_today(), 'precondition: the session date differs from the Manila date, so a current_date fallback cannot pass');

select set_config('request.jwt.claims', json_build_object('sub', pg_temp.id('01'), 'role', 'authenticated', 'aal', 'aal1', 'iat', 1790000000)::text, true);
set local role authenticated;
insert into _t select 'admin', public.record_inventory_receipt_v1(pg_temp.id('a1'), 3, 20, 'Zz S144 Shop', null, null, null, 'zz-s144-adm-key-00001');
insert into _t select 'admin_dated', public.record_inventory_receipt_v1(pg_temp.id('a1'), 1, 20, 'Zz S144 Shop', date '2026-04-01', null, null, 'zz-s144-adm-key-00002');
reset role;
select set_config('request.jwt.claims', json_build_object('role', 'service_role')::text, true);
set local role service_role;
insert into _t select 'ocr', public.apply_inventory_purchase(pg_temp.id('a2'), 2, 10, 'Zz S144 Shop', null, null, null);
reset role;

select is((select p.purchased_at from public.inventory_purchases p where p.id = (select (v ->> 'purchaseId')::uuid from _t where k = 'admin')), public.manila_today(),
  'record_inventory_receipt_v1 with a null date stores the Manila day');
select is((select p.purchased_at from public.inventory_purchases p where p.id = (select (v ->> 'purchaseId')::uuid from _t where k = 'admin_dated')), date '2026-04-01',
  'record_inventory_receipt_v1 keeps a date that is given');
select is((select p.purchased_at from public.inventory_purchases p where p.id = (select (v ->> 'purchase_id')::uuid from _t where k = 'ocr')), public.manila_today(),
  'apply_inventory_purchase with a null date stores the Manila day');
select is((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = 'public.record_inventory_receipt_v1(uuid,numeric,numeric,text,date,text,uuid,text,uuid,text)'::regprocedure),
  '9a56518afa5535a60e2943846b06da0e', 'record_inventory_receipt_v1 is the s144 body');
select is((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = 'public.apply_inventory_purchase(uuid,numeric,numeric,text,date,uuid,uuid)'::regprocedure),
  'ddbc3068bc74617c9a3b06dcacf0a4c2', 'apply_inventory_purchase is the s144 body');
select ok(has_function_privilege('authenticated', 'public.record_inventory_receipt_v1(uuid,numeric,numeric,text,date,text,uuid,text,uuid,text)', 'execute')
      and not has_function_privilege('anon', 'public.record_inventory_receipt_v1(uuid,numeric,numeric,text,date,text,uuid,text,uuid,text)', 'execute')
      and has_function_privilege('service_role', 'public.apply_inventory_purchase(uuid,numeric,numeric,text,date,uuid,uuid)', 'execute')
      and not has_function_privilege('authenticated', 'public.apply_inventory_purchase(uuid,numeric,numeric,text,date,uuid,uuid)', 'execute')
      and not has_function_privilege('anon', 'public.apply_inventory_purchase(uuid,numeric,numeric,text,date,uuid,uuid)', 'execute'),
  'grants unchanged: the admin receipt for authenticated only, the OCR restock for service_role only');

select * from finish();
rollback;
