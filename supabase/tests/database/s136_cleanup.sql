-- Session 136 follow-ups: release s136_followups_20270105 (migration 20270105000000_s136_followups.sql).
-- kpi_tab_v1: the KPI inventory figure low_now skips Optional items (one low normal item, one low Optional item: 1; Optional turned off: 2; the new rule is in the body once, the old never).
-- inventory_item_flags_v1: still refuses a cleaner (not_authorized, also for an unknown item), still says ok to an admin, and the body authorizes before it takes the row lock.
-- Synthetic fixtures only (uuids e1360000-..., property ...b1, names "Zz ..."). Every expected value is hand-computed in the comment above its block.
-- Nothing in this file can run without a Postgres that holds the Cascade schema (rehearsal: scripts/recovery/p6/migration-rehearsal-on-host.sh <backup> <release.json> <this file>).
begin;
select plan(8);

-- baseline grants a --no-acl restore lacks (idempotent, rolled back with the suite)
do $sr$ begin if not (select rolbypassrls from pg_roles where rolname = 'service_role') then alter role service_role bypassrls; end if; end $sr$;
grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;
grant execute on function public.current_staff_authorized(text, uuid) to authenticated, service_role;

create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('e1360000-0000-4000-8000-0000000000' || p)::uuid $$;
create function pg_temp.as_user(p_uid uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated', 'aal', 'aal1', 'iat', 1790000000)::text, true),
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
create function pg_temp.n(p_sig text, p_txt text) returns integer language sql stable as $$
  select (length(d) - length(replace(d, p_txt, ''))) / length(p_txt) from (select replace(pg_get_functiondef(to_regprocedure(p_sig)), chr(13), '') d) x
$$;

-- fixtures: one property, an admin (a1) and a cleaner (c1) of it
--   i1 Zz Toilet paper  qty 1, reorder 2   low        i2 Zz Candles  qty 0, reorder 1, optional   low by the old rule, never by the new one
--   i3 Zz Soap          qty 5, reorder 2   not low
insert into public.properties(id, name, is_active) values (pg_temp.id('b1'), 'Zz S136 cleanup', true);
insert into auth.users(id, email, raw_user_meta_data) values
  (pg_temp.id('a1'), 'zz.s136c.admin@example.invalid', '{"display_name":"Alma Zz"}'),
  (pg_temp.id('c1'), 'zz.s136c.cleaner@example.invalid', '{"display_name":"Marta Zz"}');
insert into public.staff_access_profiles(user_id, role, disabled_at) values (pg_temp.id('a1'), 'admin', null), (pg_temp.id('c1'), 'cleaner', null);
insert into public.staff_property_access(user_id, property_id) values (pg_temp.id('a1'), pg_temp.id('b1')), (pg_temp.id('c1'), pg_temp.id('b1'));
insert into public.inventory_items(id, property_id, name, category, qty_on_hand, reorder_below, is_active, is_optional, is_critical, units_per_purchase) values
  (pg_temp.id('11'), pg_temp.id('b1'), 'Zz Toilet paper', 'Zz Supplies', 1, 2, true, false, false, 1),
  (pg_temp.id('12'), pg_temp.id('b1'), 'Zz Candles', 'Zz Supplies', 0, 1, true, true, false, 1),
  (pg_temp.id('13'), pg_temp.id('b1'), 'Zz Soap', 'Zz Supplies', 5, 2, true, false, false, 1);

-- 1. kpi_tab_v1 ---------------------------------------------------------------------------------------------------------------------------------------------------------------------
-- low_now: i1 is low (1 <= 2), i2 is low but Optional, i3 is not low (5 > 2) -> 1.
select pg_temp.as_user(pg_temp.id('a1'));
select is(pg_temp.try(format('select (public.kpi_tab_v1(%L) -> ''inventory'' ->> ''low_now'')::integer::text::jsonb', pg_temp.id('b1'))), '1'::jsonb, 'kpi: an Optional low item is not counted in low_now');
reset role;
-- Optional turned off: i1 and i2 both low -> 2 (the predicate, not the data, did the skipping).
update public.inventory_items set is_optional = false where id = pg_temp.id('12');
select pg_temp.as_user(pg_temp.id('a1'));
select is(pg_temp.try(format('select (public.kpi_tab_v1(%L) -> ''inventory'' ->> ''low_now'')::integer::text::jsonb', pg_temp.id('b1'))), '2'::jsonb, 'kpi: the same item counts once it is not Optional');
reset role;
update public.inventory_items set is_optional = true where id = pg_temp.id('12');
select is(pg_temp.n('public.kpi_tab_v1(uuid,date)', 'i.is_active and not i.is_optional and i.reorder_below is not null and i.qty_on_hand <= i.reorder_below'), 1, 'kpi: new rule once');
select is(pg_temp.n('public.kpi_tab_v1(uuid,date)', 'i.is_active and i.reorder_below is not null and i.qty_on_hand <= i.reorder_below'), 0, 'kpi: old rule never');

-- 2. inventory_item_flags_v1 ---------------------------------------------------------------------------------------------------------------------------------------------------------
select pg_temp.as_user(pg_temp.id('c1'));
select is(pg_temp.try(format('select public.inventory_item_flags_v1(%L, true, null)', pg_temp.id('13'))), '{"ok":false,"reason":"not_authorized"}'::jsonb, 'flags: a cleaner is refused');
select is(pg_temp.try(format('select public.inventory_item_flags_v1(%L, true, null)', pg_temp.id('ff'))), '{"ok":false,"reason":"not_authorized"}'::jsonb, 'flags: a cleaner never learns an item is missing');
reset role;
select pg_temp.as_user(pg_temp.id('a1'));
select is(pg_temp.try(format('select public.inventory_item_flags_v1(%L, true, null)', pg_temp.id('13'))),
  jsonb_build_object('ok', true, 'item_id', pg_temp.id('13'), 'optional', true, 'critical', false), 'flags: an admin sets Optional');
reset role;
-- the lock comes after the authorization check: the first "for update" sits after the manage_inventory check on the item's own property
select ok((select position('for update' in d) > position('current_staff_authorized(''manage_inventory'', v_prop)' in d) and position('current_staff_authorized(''manage_inventory'', v_prop)' in d) > 0
             from (select pg_get_functiondef('public.inventory_item_flags_v1(uuid,boolean,boolean)'::regprocedure) d) x), 'flags: authorizes before it locks the row');

select * from finish();
rollback;
