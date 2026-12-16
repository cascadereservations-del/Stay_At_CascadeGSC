-- Release d479_receipt_scan_20270106 (D-479, lane L1): the receipt scan RPCs. Every expected figure below is computed by hand in the comment next to it (ML-17).
-- Synthetic fixtures only (uuids d4790000-..., names "Zz D479 ..."); everything rolls back. Fixtures and table reads run as the owner role (a --no-acl restore gives authenticated no table grants);
-- only the RPC calls run as the staff roles. After the posts, "set constraints all immediate;" plays the commit-time flush of the deferred s134 sync: nothing may change.
--   Houses: b1 (main; its only supplies-type expense rows are the scan's own), b3 (F6: stock + a supplies expense line), b4 (atomic rollback), b5 (controlled item).
--   Staff: 01 owner, 03 finance (approve_payment, NOT manage_inventory), 04 cleaner (neither).
begin;
select plan(103);

-- baseline grants for a --no-acl rehearsal restore (idempotent, rolled back with the suite)
grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt(), auth.role() to anon, authenticated, service_role;
grant execute on function public.current_staff_authorized(text, uuid) to authenticated, service_role;
do $sr$ begin if not (select rolbypassrls from pg_roles where rolname = 'service_role') then alter role service_role bypassrls; end if; end $sr$;

create function pg_temp.as_user(p_uid uuid, p_aal text default 'aal1') returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated', 'aal', p_aal, 'iat', 1790000000)::text, true),
         set_config('role', 'authenticated', true);
$$;
grant execute on function pg_temp.as_user(uuid, text) to public;
create function pg_temp.try(p text) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  execute p into r;
  return coalesce(r, 'null'::jsonb);
exception when others then
  return jsonb_build_object('err', sqlstate, 'msg', sqlerrm);
end $f$;
create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('d4790000-0000-4000-8000-0000000000' || p)::uuid $$;
create function pg_temp.cat(p_prop uuid, p_slug text) returns uuid language sql stable security definer as $$ select c.id from public.expense_categories c where c.property_id = p_prop and c.slug = p_slug $$;
-- non-void ledger rows of one scan draft (stock row + expense-only rows), by the marker the post stamps on every row
create function pg_temp.nrows(p_draft uuid) returns integer language sql stable as $$
  select count(*)::integer from public.transactions t where t.ocr_raw ->> 'scan_draft_id' = p_draft::text and t.status <> 'void' $$;
create function pg_temp.qty(p_item uuid) returns numeric language sql stable as $$ select i.qty_on_hand from public.inventory_items i where i.id = p_item $$;
create function pg_temp.stock(p_draft uuid) returns public.transactions language sql stable as $$
  select t from public.transactions t where t.external_ref = 'stock:rcpt:scan:' || p_draft::text order by (t.status <> 'void') desc, t.created_at limit 1 $$;
grant execute on function pg_temp.try(text), pg_temp.id(text), pg_temp.cat(uuid, text), pg_temp.nrows(uuid), pg_temp.qty(uuid), pg_temp.stock(uuid) to public;
create temp table _t(k text primary key, v jsonb);
grant all on _t to public;

-- the failure injector for the atomic-rollback case (the s134 sync swallows its own errors, so it only trips on the expense-only row): a transaction whose payee is "Zz D479 Boom" cannot be inserted (raises the release's own error code)
create function pg_temp.boom() returns trigger language plpgsql as $$
begin
  if new.payee_name = 'Zz D479 Boom' and new.external_ref like 'admin:scan:%' then raise exception using errcode = 'D4790', message = 'boom'; end if;
  return new;
end $$;
create trigger zz_d479_boom before insert on public.transactions for each row execute function pg_temp.boom();

-- =============================================================================================================================================
-- Fixtures
-- =============================================================================================================================================
insert into auth.users(id, email) select pg_temp.id('0' || n), 'zz479-u' || n || '@example.com' from generate_series(1, 4) n;
insert into public.properties(id, name, is_active) values (pg_temp.id('b1'), 'Zz D479 House', true), (pg_temp.id('b3'), 'Zz D479 Clean Room', true),
  (pg_temp.id('b4'), 'Zz D479 Boom House', true), (pg_temp.id('b5'), 'Zz D479 Controlled House', true), (pg_temp.id('b6'), 'Zz D479 Unpriced House', true);
insert into public.staff_access_profiles(user_id, role) values (pg_temp.id('01'), 'owner'), (pg_temp.id('03'), 'finance'), (pg_temp.id('04'), 'cleaner');
insert into public.staff_property_access(user_id, property_id) select pg_temp.id('03'), x from unnest(array[pg_temp.id('b1'), pg_temp.id('b3'), pg_temp.id('b4'), pg_temp.id('b5'), pg_temp.id('b6')]) x;
insert into public.staff_property_access(user_id, property_id) values (pg_temp.id('04'), pg_temp.id('b1'));
insert into public.expense_categories(property_id, slug, label, sort_order) select x.p, c.slug, c.label, c.o
  from (values (pg_temp.id('b1')), (pg_temp.id('b3')), (pg_temp.id('b4')), (pg_temp.id('b5'))) x(p), (values ('supplies', 'Supplies', 1), ('maintenance', 'Maintenance', 2), ('repairs', 'Repairs', 3),
     ('other', 'Other', 6), ('guest_refund', 'Guest refund', 900), ('airbnb_adjustment', 'Airbnb adjustment', 901)) c(slug, label, o);
-- the s134 sync only follows purchases made after its cut-over
insert into public.app_settings(key, value) values ('s134_stock_expense_from', to_jsonb(now() - interval '1 day')) on conflict (key) do update set value = excluded.value;
insert into public.inventory_items(id, property_id, name, category, unit, qty_on_hand, is_consumable, is_active, units_per_purchase, unit_cost) values
  (pg_temp.id('a1'), pg_temp.id('b1'), 'Zz D479 Breeze', 'Laundry', 'pc', 10, true, true, 1, 2),
  (pg_temp.id('a2'), pg_temp.id('b1'), 'Zz D479 Soap', 'Toiletries', 'pc', 4, true, true, 1, 20),
  (pg_temp.id('a3'), pg_temp.id('b3'), 'Zz D479 Tissue', 'Toiletries', 'pc', 8, true, true, 1, 10),
  (pg_temp.id('a4'), pg_temp.id('b4'), 'Zz D479 Bleach', 'Cleaning', 'pc', 3, true, true, 1, 5),
  (pg_temp.id('a5'), pg_temp.id('b5'), 'Zz D479 Gas', 'Kitchen', 'pc', 2, true, true, 1, 100),
  (pg_temp.id('a6'), pg_temp.id('b6'), 'Zz D479 Sponge', 'Cleaning', 'pc', 5, true, true, 1, 10),
  (pg_temp.id('a7'), pg_temp.id('b6'), 'Zz D479 Promo Soap', 'Toiletries', 'pc', 0, true, true, 1, 0),
  (pg_temp.id('a8'), pg_temp.id('b6'), 'Zz D479 Rice Sack', 'Kitchen', 'pc', 1, true, true, 1, 1);
update public.inventory_items set movement_controlled_at = now() where id = pg_temp.id('a5');
-- drafts: description is the store text the alias is made from
insert into public.inventory_receipt_drafts(id, property_id, created_by, vendor, purchased_on, total, status, receipt_sha256, lines)
select d.id, d.prop, pg_temp.id('04'), d.vendor, public.manila_today(), d.total, d.status, repeat(d.sha, 64),
       (select jsonb_agg(jsonb_build_object('line_no', n, 'description', l.t[n]) order by n) from generate_series(1, array_length(l.t, 1)) n)
  from (values
    (pg_temp.id('d1'), pg_temp.id('b1'), 'Zz D479 Shop', 315.59::numeric, 'scan_review', 'a', array['  Breeze  6+1 Sachet!! ', 'Zz D479 Soap bar', 'Zz D479 Bulb', 'Zz D479 Towel']),
    (pg_temp.id('d2'), pg_temp.id('b1'), 'Zz D479 Shop', 60::numeric, 'scan_review', 'b', array['Zz D479 Soap bar', 'Zz D479 Gift']),
    (pg_temp.id('d3'), pg_temp.id('b1'), 'Zz D479 Shop', 175.5::numeric, 'scan_review', 'a', array['Breeze again']),
    (pg_temp.id('d4'), pg_temp.id('b3'), 'Zz D479 Hardware', 700::numeric, 'scan_review', 'c', array['Zz D479 Tissue', 'Zz D479 Pipe']),
    (pg_temp.id('d5'), pg_temp.id('b4'), 'Zz D479 Boom', 160::numeric, 'scan_review', 'd', array['Zz D479 Bleach', 'Zz D479 Lamp']),
    (pg_temp.id('d6'), pg_temp.id('b5'), 'Zz D479 Shop', 300::numeric, 'scan_review', 'e', array['Zz D479 Gas']),
    (pg_temp.id('d7'), pg_temp.id('b1'), 'Zz D479 Shop', 20::numeric, 'scan_review', 'f', array['Zz D479 Soap bar', 'Zz D479 Towel']),
    (pg_temp.id('d8'), pg_temp.id('b1'), 'Zz D479 Shop', 20::numeric, 'scan_review', '1', array['Zz D479 Soap bar']),
    (pg_temp.id('d9'), pg_temp.id('b6'), 'Zz D479 Shop', 50::numeric, 'scan_review', '2', array['Zz D479 Sponge', 'Zz D479 Promo Soap 6 free']),
    (pg_temp.id('da'), pg_temp.id('b6'), 'Zz D479 Shop', 1000::numeric, 'scan_review', '3', array['Zz D479 Rice Sack']),
    (pg_temp.id('db'), pg_temp.id('b6'), 'Zz D479 Shop', 30.01::numeric, 'scan_review', '4', array['Zz D479 Sponge', 'Zz D479 Promo Soap 9999'])) d(id, prop, vendor, total, status, sha, t0)
  , lateral (select d.t0 as t) l;
insert into public.inventory_receipt_drafts(id, property_id, vendor, total, status, lines) values
  (pg_temp.id('e1'), pg_temp.id('b1'), 'Zz D479 Staff', 10, 'draft', '[{"line_no":1,"description":"x","qty":1,"unit_cost":10}]'::jsonb);

-- =============================================================================================================================================
-- 1. grants (ML-21)
-- =============================================================================================================================================
select is((select count(*)::integer from unnest(array['receipt_scan_read_v1(uuid)', 'receipt_scan_post_v1(uuid,jsonb,jsonb,text)', 'receipt_scan_wait_v1(uuid,jsonb,jsonb,text)', 'receipt_scan_receive_v1(uuid,jsonb,text)',
    'receipt_scan_waiting_v1(uuid)', 'receipt_scan_cancel_v1(uuid)', 'receipt_scan_undo_v1(uuid,text)']) f
  where has_function_privilege('authenticated', 'public.' || f, 'execute') and not has_function_privilege('anon', 'public.' || f, 'execute') and not has_function_privilege('service_role', 'public.' || f, 'execute')), 7,
  'the seven receipt_scan RPCs: authenticated only');
select is((select count(*)::integer from unnest(array['s_d479_inventory_receipt_core_v1(uuid,numeric,numeric,text,date,text,uuid,text,uuid,text)', 's_d479_scan_check_v1(public.inventory_receipt_drafts,jsonb,jsonb,boolean)',
    's_d479_scan_dup_v1(public.inventory_receipt_drafts)', 's_d479_scan_post_core_v1(uuid,jsonb,jsonb,text,boolean)', 's_d479_alias_norm_v1(text)']) f
  where has_function_privilege('authenticated', 'public.' || f, 'execute') or has_function_privilege('anon', 'public.' || f, 'execute') or has_function_privilege('service_role', 'public.' || f, 'execute')), 0,
  'the private core and the helpers have no grant to any client role');
select ok(not has_table_privilege('authenticated', 'public.receipt_item_aliases', 'select') and not has_table_privilege('anon', 'public.receipt_item_aliases', 'select')
      and has_table_privilege('service_role', 'public.receipt_item_aliases', 'select') and not has_table_privilege('service_role', 'public.receipt_item_aliases', 'insert')
      and (select c.relrowsecurity from pg_class c where c.oid = 'public.receipt_item_aliases'::regclass), 'receipt_item_aliases: RLS on, service_role reads, no client grant');
select is((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = 'public.record_inventory_receipt_v1(uuid,numeric,numeric,text,date,text,uuid,text,uuid,text)'::regprocedure),
  '9a56518afa5535a60e2943846b06da0e', 'record_inventory_receipt_v1 is untouched (s144 body)');
select is((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = 'public.s_d479_inventory_receipt_core_v1(uuid,numeric,numeric,text,date,text,uuid,text,uuid,text)'::regprocedure),
  '729584d60a34e20b37d9aded198549fa', 'the private core is the live receipt body without its manage_inventory line');
select is(public.s_d479_alias_norm_v1('  Breeze  6+1 Sachet!! '), 'breeze 6 1 sachet', 'alias_norm: lower case, runs of other characters one space, trimmed');
select ok((select p.prosecdef and (p.proconfig @> array['search_path='] or p.proconfig @> array['search_path=""']) from pg_proc p where p.oid = 'public.receipt_scan_post_v1(uuid,jsonb,jsonb,text)'::regprocedure),
  'receipt_scan_post_v1 is security definer with an empty search_path');

-- =============================================================================================================================================
-- 2. who may call (finance has approve_payment, not manage_inventory)
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('03'));
insert into _t select 'fin_inv', to_jsonb(public.current_staff_authorized('manage_inventory', pg_temp.id('b1')));
insert into _t select 'fin_pay', to_jsonb(public.current_staff_authorized('approve_payment', pg_temp.id('b1')));
reset role;
select ok((select v = 'false'::jsonb from _t where k = 'fin_inv') and (select v = 'true'::jsonb from _t where k = 'fin_pay'), 'precondition: the finance role has approve_payment and not manage_inventory');

select pg_temp.as_user(pg_temp.id('04'));
insert into _t select 'cl_post', public.receipt_scan_post_v1(pg_temp.id('d1'), '[]'::jsonb, '{"method":"cash"}'::jsonb, 'zz-d479-key-cleaner-1');
insert into _t select 'cl_read', public.receipt_scan_read_v1(pg_temp.id('d1'));
insert into _t select 'cl_wait', public.receipt_scan_waiting_v1(pg_temp.id('b1'));
insert into _t select 'cl_cancel', public.receipt_scan_cancel_v1(pg_temp.id('d1'));
insert into _t select 'cl_undo', public.receipt_scan_undo_v1(pg_temp.id('d1'), 'cleaner tries');
reset role;
select is((select v ->> 'error' from _t where k = 'cl_post'), 'forbidden', 'a cleaner cannot post');
select is((select v ->> 'error' from _t where k = 'cl_read'), 'forbidden', 'a cleaner cannot read a scan');
select is((select v ->> 'error' from _t where k = 'cl_wait'), 'forbidden', 'a cleaner cannot list waiting scans');
select is((select v ->> 'error' from _t where k = 'cl_cancel'), 'forbidden', 'a cleaner cannot cancel a scan');
select is((select v ->> 'error' from _t where k = 'cl_undo'), 'forbidden', 'a cleaner cannot undo a scan');

select pg_temp.as_user(pg_temp.id('03'));
insert into _t select 'core', pg_temp.try('select public.s_d479_inventory_receipt_core_v1(''' || pg_temp.id('a1') || ''', 1, 1, null, null, null, null, ''zz-d479-key-core-0001'', null, null)');
reset role;
select is((select v ->> 'err' from _t where k = 'core'), '42501', 'an authenticated user cannot call the private core');

-- =============================================================================================================================================
-- 3. staff supply flow never shows or acts on a scan draft (ML-11)
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('01'));
insert into _t select 'st_read', public.inventory_receipt_draft_v1(pg_temp.id('d1'));
insert into _t select 'st_confirm', public.inventory_receipt_confirm_v1(pg_temp.id('d1'), '[]'::jsonb, public.manila_today(), 'zz-d479-key-staff-001');
insert into _t select 'st_cancel', public.inventory_receipt_cancel_v1(pg_temp.id('d1'));
insert into _t select 'st_undo', public.inventory_receipt_undo_v1(pg_temp.id('d1'));
insert into _t select 'st_read_ok', public.inventory_receipt_draft_v1(pg_temp.id('e1'));
reset role;
select is((select v ->> 'error' from _t where k = 'st_read'), 'not_found', 'the staff reader answers not_found for a scan draft');
select is((select v ->> 'ok' from _t where k = 'st_read_ok'), 'true', 'the staff reader still reads a staff draft');
select is((select v ->> 'error' from _t where k = 'st_confirm'), 'not_draft', 'staff confirm refuses a scan draft');
select is((select v ->> 'error' from _t where k = 'st_cancel'), 'not_draft', 'staff cancel refuses a scan draft');
select is((select v ->> 'error' from _t where k = 'st_undo'), 'not_confirmed', 'staff undo refuses a scan draft');
select is((select d.status from public.inventory_receipt_drafts d where d.id = pg_temp.id('d1')), 'scan_review', 'the scan draft is unchanged by the staff calls');

-- =============================================================================================================================================
-- 4. refusals before any write
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('03'));
-- a bad method; a line missing from the answer; every line home; a home line is not enough; a bad last4
insert into _t select 'bad_meth', public.receipt_scan_post_v1(pg_temp.id('d8'), jsonb_build_array(jsonb_build_object('line_no', 1, 'kind', 'stock', 'item_id', pg_temp.id('a2'), 'packs', 1, 'pack_size', 1, 'line_total', 20)), '{"method":"bitcoin"}'::jsonb, 'zz-d479-key-method-01');
insert into _t select 'no_meth', public.receipt_scan_post_v1(pg_temp.id('d8'), jsonb_build_array(jsonb_build_object('line_no', 1, 'kind', 'stock', 'item_id', pg_temp.id('a2'), 'packs', 1, 'pack_size', 1, 'line_total', 20)), '{}'::jsonb, 'zz-d479-key-method-02');
insert into _t select 'bad_l4', public.receipt_scan_post_v1(pg_temp.id('d8'), jsonb_build_array(jsonb_build_object('line_no', 1, 'kind', 'stock', 'item_id', pg_temp.id('a2'), 'packs', 1, 'pack_size', 1, 'line_total', 20)), '{"method":"card","card_last4":"12a4"}'::jsonb, 'zz-d479-key-method-03');
insert into _t select 'short', public.receipt_scan_post_v1(pg_temp.id('d7'), jsonb_build_array(jsonb_build_object('line_no', 1, 'kind', 'stock', 'item_id', pg_temp.id('a2'), 'packs', 1, 'pack_size', 1, 'line_total', 20)), '{"method":"cash"}'::jsonb, 'zz-d479-key-short-001');
insert into _t select 'allhome', public.receipt_scan_post_v1(pg_temp.id('d8'), jsonb_build_array(jsonb_build_object('line_no', 1, 'kind', 'home')), '{"method":"cash"}'::jsonb, 'zz-d479-key-home-0001');
insert into _t select 'text_num', public.receipt_scan_post_v1(pg_temp.id('d8'), jsonb_build_array(jsonb_build_object('line_no', 1, 'kind', 'stock', 'item_id', pg_temp.id('a2'), 'packs', 'abc', 'pack_size', 1, 'line_total', 20)), '{"method":"cash"}'::jsonb, 'zz-d479-key-text-0001');
insert into _t select 'neg_num', public.receipt_scan_post_v1(pg_temp.id('d8'), jsonb_build_array(jsonb_build_object('line_no', 1, 'kind', 'stock', 'item_id', pg_temp.id('a2'), 'packs', 1, 'pack_size', 1, 'line_total', -5)), '{"method":"cash"}'::jsonb, 'zz-d479-key-neg-00001');
insert into _t select 'foreign_item', public.receipt_scan_post_v1(pg_temp.id('d8'), jsonb_build_array(jsonb_build_object('line_no', 1, 'kind', 'stock', 'item_id', pg_temp.id('a3'), 'packs', 1, 'pack_size', 1, 'line_total', 20)), '{"method":"cash"}'::jsonb, 'zz-d479-key-foreign-01');
insert into _t select 'sys_cat', public.receipt_scan_post_v1(pg_temp.id('d8'), jsonb_build_array(jsonb_build_object('line_no', 1, 'kind', 'expense', 'category_id', pg_temp.cat(pg_temp.id('b1'), 'guest_refund'), 'line_total', 20)), '{"method":"cash"}'::jsonb, 'zz-d479-key-syscat-01');
insert into _t select 'short_key', pg_temp.try('select public.receipt_scan_post_v1(''' || pg_temp.id('d8') || ''', ''[]''::jsonb, ''{}''::jsonb, ''short'')');
reset role;
select is((select v ->> 'error' from _t where k = 'bad_meth'), 'bad_method', 'an unknown payment method is refused');
select is((select v ->> 'error' from _t where k = 'no_meth'), 'bad_method', 'a post without a method is refused');
select is((select v ->> 'error' from _t where k = 'bad_l4'), 'bad_method', 'a card_last4 that is not four digits is refused');
select is((select v ->> 'error' from _t where k = 'short'), 'bad_lines', 'an answer that leaves a draft line out is refused');
select is((select v ->> 'error' from _t where k = 'allhome'), 'bad_lines', 'an answer with only home lines is refused');
select is((select v ->> 'error' from _t where k = 'text_num'), 'bad_lines', 'a non-numeric quantity is refused as bad_lines, not a cast error (ML-67)');
select is((select v ->> 'error' from _t where k = 'neg_num'), 'bad_lines', 'a negative line total is refused');
select is((select v ->> 'error' from _t where k = 'foreign_item'), 'bad_lines', 'an item of another house is refused');
select is((select v ->> 'error' from _t where k = 'sys_cat'), 'bad_lines', 'a system category (guest_refund) is refused');
select is((select v from _t where k = 'short_key') ->> 'err', '22023', 'a short idempotency key is refused');
select is((select count(*)::integer from public.inventory_receipt_drafts d where d.id in (pg_temp.id('d7'), pg_temp.id('d8')) and d.status = 'scan_review'), 2, 'the refused drafts are still scan_review');

-- =============================================================================================================================================
-- 5. the mixed receipt (d1): finance posts, card 4242
--   line 1 Breeze  5 packs x 7        = +35 units, line_total 175.50  (remember: alias breeze 6 1 sachet, pack_factor 7)
--   line 2 Soap    2 packs x 1        = +2 units,  line_total  40.10
--   line 3 other   expense-only                    line_total  99.99  (category other, its own ledger row)
--   line 4 home    left out
--   stock row amount = 175.50 + 40.10 = 215.60 (not 215.60 + 99.99, and not the 4-decimal drift of 35 x 5.0143 = 175.5005)
--   Breeze 10 + 35 = 45; Soap 4 + 2 = 6
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('03'));
insert into _t select 'post1', public.receipt_scan_post_v1(pg_temp.id('d1'), jsonb_build_array(
    jsonb_build_object('line_no', 1, 'kind', 'stock', 'item_id', pg_temp.id('a1'), 'packs', 5, 'pack_size', 7, 'line_total', 175.50, 'remember', true),
    jsonb_build_object('line_no', 2, 'kind', 'stock', 'item_id', pg_temp.id('a2'), 'packs', 2, 'pack_size', 1, 'line_total', 40.10),
    jsonb_build_object('line_no', 3, 'kind', 'expense', 'category_id', pg_temp.cat(pg_temp.id('b1'), 'other'), 'line_total', 99.99),
    jsonb_build_object('line_no', 4, 'kind', 'home')), '{"method":"card","card_last4":"4242"}'::jsonb, 'zz-d479-key-post-d1-1');
reset role;
set constraints all immediate;
select is((select v ->> 'ok' from _t where k = 'post1'), 'true', 'a finance user (no manage_inventory) posts the mixed receipt');
select is(pg_temp.qty(pg_temp.id('a1')), 45::numeric, 'Breeze: 5 packs x pack_size 7 = +35 units (10 + 35 = 45)');
select is(pg_temp.qty(pg_temp.id('a2')), 6::numeric, 'Soap: 2 units (4 + 2 = 6)');
select is((select count(*)::integer from public.transactions t where t.external_ref = 'stock:rcpt:scan:' || pg_temp.id('d1')::text and t.status <> 'void'), 1, 'exactly one stock ledger row for the receipt');
select is((pg_temp.stock(pg_temp.id('d1'))).gross_amount, 215.60::numeric, 'F10: the stock row = the Cascade stock lines to the centavo (175.50 + 40.10), home and expense-only lines left out');
select is((pg_temp.stock(pg_temp.id('d1'))).status, 'confirmed', 'F6: the stock row is confirmed, not pending_review, after the flush');
select is((pg_temp.stock(pg_temp.id('d1'))).payment_method, 'card', 'the stock row carries payment_method after the flush');
select is((pg_temp.stock(pg_temp.id('d1'))).ocr_raw ->> 'card_last4', '4242', 'the stock row carries card_last4 after the flush');
select is((pg_temp.stock(pg_temp.id('d1'))).ocr_raw ->> 'receipt_sha256', repeat('a', 64), 'the stock row carries the receipt hash');
select is((select count(*)::integer from public.transactions t where t.external_ref = 'admin:scan:' || pg_temp.id('d1')::text || ':e1' and t.status = 'confirmed' and t.gross_amount = 99.99
            and t.category = 'other' and t.payment_method = 'card' and t.receipt_image_path is null), 1, 'the expense-only line is its own confirmed row: 99.99, other, card, no file');
select is(pg_temp.nrows(pg_temp.id('d1')), 2, 'two ledger rows for the scan in all (stock + one expense-only)');
select is((select d.status || '/' || d.transaction_id::text from public.inventory_receipt_drafts d where d.id = pg_temp.id('d1')), 'scan_posted/' || (pg_temp.stock(pg_temp.id('d1'))).id::text, 'the draft is scan_posted and points at the stock row');
select is((select a.pack_factor from public.receipt_item_aliases a where a.property_id = pg_temp.id('b1') and a.alias_norm = 'breeze 6 1 sachet' and a.item_id = pg_temp.id('a1')), 7::numeric, 'remember: the alias is written with pack_factor 7');
select is((select count(*)::integer from public.receipt_item_aliases a where a.property_id = pg_temp.id('b1')), 1, 'only the line asked to be remembered made an alias');

-- same key again = the stored answer, no second post
select pg_temp.as_user(pg_temp.id('03'));
insert into _t select 'replay1', public.receipt_scan_post_v1(pg_temp.id('d1'), '[]'::jsonb, '{"method":"cash"}'::jsonb, 'zz-d479-key-post-d1-1');
insert into _t select 'again1', public.receipt_scan_post_v1(pg_temp.id('d1'), '[]'::jsonb, '{"method":"cash"}'::jsonb, 'zz-d479-key-post-d1-2');
reset role;
set constraints all immediate;
select is((select v ->> 'replay' from _t where k = 'replay1') || '/' || (select v ->> 'ok' from _t where k = 'replay1'), 'true/true', 'the same key again answers replay true');
select is(pg_temp.qty(pg_temp.id('a1')) || '/' || pg_temp.qty(pg_temp.id('a2')) || '/' || pg_temp.nrows(pg_temp.id('d1')), '45.00/6.00/2', 'the replay posted nothing more (stock and ledger unchanged)');
select is((select v ->> 'error' from _t where k = 'again1'), 'bad_status', 'a different key on a posted draft is bad_status');

-- =============================================================================================================================================
-- 6. the same file again is refused (d3 has the hash of d1)
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('03'));
insert into _t select 'dup', public.receipt_scan_post_v1(pg_temp.id('d3'), jsonb_build_array(jsonb_build_object('line_no', 1, 'kind', 'stock', 'item_id', pg_temp.id('a1'), 'packs', 1, 'pack_size', 1, 'line_total', 2)),
  '{"method":"cash"}'::jsonb, 'zz-d479-key-post-d3-1');
insert into _t select 'dup_wait', public.receipt_scan_wait_v1(pg_temp.id('d3'), jsonb_build_array(jsonb_build_object('line_no', 1, 'kind', 'stock', 'item_id', pg_temp.id('a1'), 'packs', 1, 'pack_size', 1, 'line_total', 2)),
  '{}'::jsonb, 'zz-d479-key-wait-d3-1');
reset role;
select is((select v ->> 'error' || '/' || (v ->> 'draft_id') from _t where k = 'dup'), 'duplicate_receipt/' || pg_temp.id('d1')::text, 'the same sha256 is refused as duplicate_receipt and names the first draft');
select is((select v ->> 'error' from _t where k = 'dup_wait'), 'duplicate_receipt', 'waiting the same file is refused too');
select is(pg_temp.qty(pg_temp.id('a1')), 45::numeric, 'the duplicate posted no stock');

-- =============================================================================================================================================
-- 7. unpaid -> wait -> receive posts once (d2: Soap 3 packs x 1 = +3 units, 60.00; line 2 home)
--    Soap 6 + 3 = 9 after the receive
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('03'));
insert into _t select 'wait2', public.receipt_scan_wait_v1(pg_temp.id('d2'), jsonb_build_array(
    jsonb_build_object('line_no', 1, 'kind', 'stock', 'item_id', pg_temp.id('a2'), 'packs', 3, 'pack_size', 1, 'line_total', 60),
    jsonb_build_object('line_no', 2, 'kind', 'home')), '{}'::jsonb, 'zz-d479-key-wait-d2-1');
insert into _t select 'list2', public.receipt_scan_waiting_v1(pg_temp.id('b1'));
insert into _t select 'read2', public.receipt_scan_read_v1(pg_temp.id('d2'));
reset role;
select is((select v ->> 'status' from _t where k = 'wait2'), 'scan_waiting', 'wait: the draft is scan_waiting');
select is(pg_temp.qty(pg_temp.id('a2')) || '/' || (select count(*) from public.transactions t where t.external_ref like 'stock:rcpt:scan:' || pg_temp.id('d2')::text || '%'), '6.00/0', 'wait posts nothing: no stock, no ledger row');
select is((select jsonb_array_length(v -> 'rows') || '/' || (v -> 'rows' -> 0 ->> 'id') || '/' || (v -> 'rows' -> 0 ->> 'line_count') from _t where k = 'list2'), '1/' || pg_temp.id('d2')::text || '/2', 'the waiting list shows d2 with 2 lines');
select is((select jsonb_array_length(v -> 'lines') || '/' || (v #>> '{draft,status}') || '/' || (select count(*) from jsonb_array_elements(v -> 'categories') c where c ->> 'name' = 'Other')
            || '/' || (select count(*) from jsonb_array_elements(v -> 'categories') c where c ->> 'name' = 'Guest refund') from _t where k = 'read2'), '2/scan_waiting/1/0', 'read: 2 lines, the status, categories without the system ones');

select pg_temp.as_user(pg_temp.id('03'));
insert into _t select 'recv2', public.receipt_scan_receive_v1(pg_temp.id('d2'), '{"method":"gcash"}'::jsonb, 'zz-d479-key-recv-d2-1');
reset role;
set constraints all immediate;
select is(pg_temp.qty(pg_temp.id('a2')), 9::numeric, 'receive posts the stock once (6 + 3 = 9)');
select is((pg_temp.stock(pg_temp.id('d2'))).gross_amount || '/' || (pg_temp.stock(pg_temp.id('d2'))).payment_method || '/' || (pg_temp.stock(pg_temp.id('d2'))).status, '60.00/gcash/confirmed', 'receive: the stock row is 60.00, gcash, confirmed');
select pg_temp.as_user(pg_temp.id('03'));
insert into _t select 'recv2b', public.receipt_scan_receive_v1(pg_temp.id('d2'), '{"method":"gcash"}'::jsonb, 'zz-d479-key-recv-d2-1');
insert into _t select 'recv2c', public.receipt_scan_receive_v1(pg_temp.id('d2'), '{"method":"gcash"}'::jsonb, 'zz-d479-key-recv-d2-2');
reset role;
set constraints all immediate;
select is((select v ->> 'replay' from _t where k = 'recv2b') || '/' || pg_temp.qty(pg_temp.id('a2')) || '/' || pg_temp.nrows(pg_temp.id('d2')), 'true/9.00/1', 'the receive again with the same key posts nothing more');
select is((select v ->> 'error' from _t where k = 'recv2c'), 'bad_status', 'a second receive with another key is bad_status');

-- =============================================================================================================================================
-- 8. F6: a supplies expense line next to stock lines does not push the stock row to pending_review (house b3; Tissue 8 + 4 = 12)
--    stock 4 x 1 at 200.00; expense-only supplies 500.00
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('03'));
insert into _t select 'post4', public.receipt_scan_post_v1(pg_temp.id('d4'), jsonb_build_array(
    jsonb_build_object('line_no', 1, 'kind', 'stock', 'item_id', pg_temp.id('a3'), 'packs', 4, 'pack_size', 1, 'line_total', 200),
    jsonb_build_object('line_no', 2, 'kind', 'expense', 'category_id', pg_temp.cat(pg_temp.id('b3'), 'supplies'), 'line_total', 500)), '{"method":"cash"}'::jsonb, 'zz-d479-key-post-d4-1');
reset role;
set constraints all immediate;
select is((select v ->> 'ok' from _t where k = 'post4'), 'true', 'F6: the stock + supplies receipt posts');
select is((pg_temp.stock(pg_temp.id('d4'))).status || '/' || (pg_temp.stock(pg_temp.id('d4'))).gross_amount, 'confirmed/200.00', 'F6: the stock row stays confirmed at 200.00 after the flush (not pending_review)');
select is((select count(*)::integer from public.transactions t where t.external_ref = 'admin:scan:' || pg_temp.id('d4')::text || ':e1' and t.status = 'confirmed' and t.category = 'supplies' and t.gross_amount = 500), 1, 'F6: the supplies expense-only row is confirmed at 500.00');
select is((select count(*)::integer from public.transactions t where t.property_id = pg_temp.id('b3') and t.status <> 'void'), 2, 'F6: two ledger rows in all for the house (no duplicate from the sync)');

-- =============================================================================================================================================
-- 9. atomic: an expense row that cannot be written leaves nothing behind (house b4; Bleach 3, vendor "Zz D479 Boom" trips the injector)
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('03'));
insert into _t select 'boom', public.receipt_scan_post_v1(pg_temp.id('d5'), jsonb_build_array(
    jsonb_build_object('line_no', 1, 'kind', 'stock', 'item_id', pg_temp.id('a4'), 'packs', 2, 'pack_size', 1, 'line_total', 40),
    jsonb_build_object('line_no', 2, 'kind', 'expense', 'category_id', pg_temp.cat(pg_temp.id('b4'), 'other'), 'line_total', 120)), '{"method":"cash"}'::jsonb, 'zz-d479-key-post-d5-1');
reset role;
set constraints all immediate;
select is((select v ->> 'ok' || '/' || (v ->> 'error') from _t where k = 'boom'), 'false/boom', 'a refused expense row answers ok false with its error name (here the injector''s)');
select is(pg_temp.qty(pg_temp.id('a4')) || '/' || (select count(*) from public.inventory_purchases p where p.item_id = pg_temp.id('a4')) || '/' || (select count(*) from public.transactions t where t.property_id = pg_temp.id('b4')), '3.00/0/0',
  'nothing was written: stock unchanged, no purchase, no ledger row');
select is((select d.status from public.inventory_receipt_drafts d where d.id = pg_temp.id('d5')), 'scan_review', 'the draft is still scan_review');
update public.inventory_receipt_drafts set vendor = 'Zz D479 Shop' where id = pg_temp.id('d5');
select pg_temp.as_user(pg_temp.id('03'));
insert into _t select 'boom2', public.receipt_scan_post_v1(pg_temp.id('d5'), jsonb_build_array(
    jsonb_build_object('line_no', 1, 'kind', 'stock', 'item_id', pg_temp.id('a4'), 'packs', 2, 'pack_size', 1, 'line_total', 40),
    jsonb_build_object('line_no', 2, 'kind', 'expense', 'category_id', pg_temp.cat(pg_temp.id('b4'), 'other'), 'line_total', 120)), '{"method":"cash"}'::jsonb, 'zz-d479-key-post-d5-1');
reset role;
set constraints all immediate;
select is((select v ->> 'ok' from _t where k = 'boom2'), 'true', 'the corrected draft posts with the same key');
select is(pg_temp.qty(pg_temp.id('a4')) || '/' || (select count(*) from public.inventory_purchases p where p.item_id = pg_temp.id('a4')) || '/' || pg_temp.nrows(pg_temp.id('d5')) || '/' || (pg_temp.stock(pg_temp.id('d5'))).gross_amount,
  '5.00/1/2/40.00', 'after the retry: stock 3 + 2 = 5, one purchase, two ledger rows, stock row 40.00');

-- =============================================================================================================================================
-- 10. a movement-controlled item: finance gets a plain refusal, no half post (house b5)
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('03'));
insert into _t select 'ctrl', public.receipt_scan_post_v1(pg_temp.id('d6'), jsonb_build_array(jsonb_build_object('line_no', 1, 'kind', 'stock', 'item_id', pg_temp.id('a5'), 'packs', 3, 'pack_size', 1, 'line_total', 300)),
  '{"method":"cash"}'::jsonb, 'zz-d479-key-post-d6-1');
reset role;
select is((select v ->> 'error' || '/' || (v ->> 'reason') || '/' || (v ->> 'line_no') from _t where k = 'ctrl'), 'bad_lines/controlled_item/1', 'finance cannot post a movement-controlled item: bad_lines with the reason and line');
select is(pg_temp.qty(pg_temp.id('a5')), 2::numeric, 'the controlled item stock is untouched');

-- =============================================================================================================================================
-- 11. cancel
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('03'));
insert into _t select 'cancel8', public.receipt_scan_cancel_v1(pg_temp.id('d8'));
insert into _t select 'cancel8b', public.receipt_scan_cancel_v1(pg_temp.id('d8'));
insert into _t select 'cancel1', public.receipt_scan_cancel_v1(pg_temp.id('d1'));
reset role;
select is((select v ->> 'status' from _t where k = 'cancel8') || '/' || (select d.status from public.inventory_receipt_drafts d where d.id = pg_temp.id('d8')), 'cancelled/cancelled', 'cancel moves a scan_review draft to cancelled');
select is((select v ->> 'ok' from _t where k = 'cancel8b'), 'true', 'cancel again is ok (idempotent)');
select is((select v ->> 'error' from _t where k = 'cancel1'), 'bad_status', 'a posted scan cannot be cancelled (undo it)');

-- =============================================================================================================================================
-- 12. undo (d1): stock and unit cost back, both ledger rows void, terminal
-- =============================================================================================================================================
select ok((select i.unit_cost from public.inventory_items i where i.id = pg_temp.id('a1')) <> 2, 'precondition: the post moved the Breeze unit cost');
select pg_temp.as_user(pg_temp.id('03'));
insert into _t select 'undo_short', public.receipt_scan_undo_v1(pg_temp.id('d1'), 'x');
insert into _t select 'undo1', public.receipt_scan_undo_v1(pg_temp.id('d1'), 'wrong receipt');
insert into _t select 'undo1b', public.receipt_scan_undo_v1(pg_temp.id('d1'), 'wrong receipt');
insert into _t select 'repost1', public.receipt_scan_post_v1(pg_temp.id('d1'), '[]'::jsonb, '{"method":"cash"}'::jsonb, 'zz-d479-key-post-d1-1');
reset role;
set constraints all immediate;
select is((select v ->> 'error' from _t where k = 'undo_short'), 'reason_required', 'undo needs a reason');
select is((select v ->> 'ok' || '/' || (v ->> 'status') from _t where k = 'undo1'), 'true/scan_undone', 'undo answers ok and scan_undone');
select is(pg_temp.qty(pg_temp.id('a1')) || '/' || pg_temp.qty(pg_temp.id('a2')), '10.00/7.00', 'undo restores stock: Breeze 45 - 35 = 10; Soap 9 - 2 = 7 (the +3 of d2 stays)');
select is((select i.unit_cost from public.inventory_items i where i.id = pg_temp.id('a1')), 2::numeric, 'undo restores the Breeze unit cost (2)');
select is((select count(*)::integer from public.transactions t where t.ocr_raw ->> 'scan_draft_id' = pg_temp.id('d1')::text and t.status = 'void'), 2, 'undo voids both the stock row and the expense-only row');
select is(pg_temp.nrows(pg_temp.id('d1')), 0, 'no live ledger row is left for the undone scan');
select is((select count(*)::integer from public.inventory_purchases p where p.notes like '%scan:' || pg_temp.id('d1')::text || '%'), 0, 'the purchases of the undone scan are gone');
select is((select d.status from public.inventory_receipt_drafts d where d.id = pg_temp.id('d1')), 'scan_undone', 'the draft is scan_undone');
select is((select v ->> 'error' from _t where k = 'undo1b'), 'bad_status', 'F9: a second undo is bad_status (terminal)');
select is((select v ->> 'error' from _t where k = 'repost1'), 'bad_status', 'F9: an undone draft cannot be posted again, even with its old key');
select is(pg_temp.nrows(pg_temp.id('d1')) || '/' || pg_temp.qty(pg_temp.id('a1')), '0/10.00', 'the refused re-post wrote nothing');
-- the other receipts on the same house are untouched by the undo
select is((pg_temp.stock(pg_temp.id('d2'))).status || '/' || pg_temp.nrows(pg_temp.id('d2')), 'confirmed/1', 'ML-79: the undo voided only its own rows (d2 is untouched)');

-- =============================================================================================================================================
-- 13. unpriced lines (house b6): the person's line totals are the whole amount, so the row ends like a fully priced receipt's row (complete, confirmed, sync-owned)
--   d9  Sponge 1 x 1 at 50.00 + a free promo pack 1 x 6 at 0.00        -> +1 and +6 units; row 50.00        (Sponge 5 -> 6, Promo Soap 0 -> 6)
--   d10 Rice 1 x 9999 units at 1000.00: the unit cost 0.1000 x 9999 = 999.90 is what the sync adds; the row must say 1000.00 (F10: drift 0.10 >= 0.005)
--   d11 Sponge 1 x 1 at 30.00 + Promo 1 x 9999 at 0.01: unit cost 0.01 / 9999 rounds to 0.0000 -> unpriced for the sync; row 30.01   (Sponge 6 -> 7, Promo 6 -> 10005)
-- =============================================================================================================================================
select pg_temp.as_user(pg_temp.id('03'));
insert into _t select 'post9', public.receipt_scan_post_v1(pg_temp.id('d9'), jsonb_build_array(
    jsonb_build_object('line_no', 1, 'kind', 'stock', 'item_id', pg_temp.id('a6'), 'packs', 1, 'pack_size', 1, 'line_total', 50),
    jsonb_build_object('line_no', 2, 'kind', 'stock', 'item_id', pg_temp.id('a7'), 'packs', 1, 'pack_size', 6, 'line_total', 0)), '{"method":"cash"}'::jsonb, 'zz-d479-key-post-d9-1');
insert into _t select 'post10', public.receipt_scan_post_v1(pg_temp.id('da'), jsonb_build_array(
    jsonb_build_object('line_no', 1, 'kind', 'stock', 'item_id', pg_temp.id('a8'), 'packs', 1, 'pack_size', 9999, 'line_total', 1000)), '{"method":"cash"}'::jsonb, 'zz-d479-key-post-d10-1');
insert into _t select 'post11', public.receipt_scan_post_v1(pg_temp.id('db'), jsonb_build_array(
    jsonb_build_object('line_no', 1, 'kind', 'stock', 'item_id', pg_temp.id('a6'), 'packs', 1, 'pack_size', 1, 'line_total', 30),
    jsonb_build_object('line_no', 2, 'kind', 'stock', 'item_id', pg_temp.id('a7'), 'packs', 1, 'pack_size', 9999, 'line_total', 0.01)), '{"method":"cash"}'::jsonb, 'zz-d479-key-post-d11-1');
reset role;
set constraints all immediate;
select is((select v ->> 'ok' from _t where k = 'post9'), 'true', 'a receipt with a 0.00 stock line posts');
select is(pg_temp.qty(pg_temp.id('a7')) || '/' || pg_temp.qty(pg_temp.id('a8')), '10005.00/10000.00', 'the 0.00 line still adds its 6 units; 9999 units of Rice (6 + 9999 Promo after d11 = 10005; Rice 1 + 9999 = 10000)');
select is((pg_temp.stock(pg_temp.id('d9'))).status || '/' || (pg_temp.stock(pg_temp.id('d9'))).gross_amount, 'confirmed/50.00', 'a 0.00 line: the row is confirmed at 50.00, as a fully priced receipt');
select is((pg_temp.stock(pg_temp.id('d9'))).ocr_raw ->> 's134_incomplete', 'false', 'a 0.00 line: s134_incomplete is cleared');
select is((pg_temp.stock(pg_temp.id('d9'))).ocr_raw ->> 's134_auto' || '/' || ((pg_temp.stock(pg_temp.id('d9'))).ocr_raw ->> 's134_amount')::numeric, 'true/50', 'a 0.00 line: the row stays sync-owned (s134_auto true, s134_amount = gross)');
select is((pg_temp.stock(pg_temp.id('da'))).gross_amount, 1000.00::numeric, 'F10: 9999 units for 1000.00 -> the row is 1000.00, not the sync sum 999.90 (fails if the exact-total override is dropped)');
select is((pg_temp.stock(pg_temp.id('da'))).status || '/' || ((pg_temp.stock(pg_temp.id('da'))).ocr_raw ->> 's134_amount')::numeric, 'confirmed/1000', 'F10: confirmed, s134_amount = gross');
select is((pg_temp.stock(pg_temp.id('db'))).status || '/' || (pg_temp.stock(pg_temp.id('db'))).gross_amount || '/' || ((pg_temp.stock(pg_temp.id('db'))).ocr_raw ->> 's134_incomplete'), 'confirmed/30.01/false',
  'a sub-centavo unit price: confirmed at 30.01, not incomplete');
select is(pg_temp.nrows(pg_temp.id('db')), 1, 'one ledger row for the sub-centavo receipt');

-- promo edit gap (Lloyd 2026-12-16): a later edit of a purchase in a scan group with a 0.00 line keeps the row complete and confirmed
update public.inventory_purchases set qty = qty * 2 where expense_group = 'rcpt:scan:' || pg_temp.id('d9')::text and item_id = pg_temp.id('a7');
set constraints all immediate;
select is((pg_temp.stock(pg_temp.id('d9'))).status || '/' || ((pg_temp.stock(pg_temp.id('d9'))).ocr_raw ->> 's134_incomplete'), 'confirmed/false',
  'promo edit: editing the 0.00 line of a scanned receipt keeps the row confirmed and complete (s134 would mark it incomplete and send it back to review)');
select is((pg_temp.stock(pg_temp.id('d9'))).gross_amount, 50.00::numeric, 'promo edit: the amount stays 50.00 (the free line adds nothing)');
select is(md5(replace(p.prosrc, chr(13), '')), '60418b30b928a45b74c9ca5e5691e3ef', 'the s134 sync differs from the s134 body only by the scan-group clause') from pg_proc p where p.oid = 'public.s_stock_expense_sync_v1(text)'::regprocedure;

-- =============================================================================================================================================
-- 14. cleanup minors (d479_cleanup_20270107): sub-centavo cost, the 3-day hold, a 'new' line that names a controlled item, the file of an undone scan
-- =============================================================================================================================================
select is((select p.unit_cost from public.inventory_purchases p where p.expense_group = 'rcpt:scan:' || pg_temp.id('db')::text and p.item_id = pg_temp.id('a7')), 0::numeric,
  'sub-centavo: the purchase unit cost rounds to 0 (the row still carries 30.01)');

-- an unlinked supplies expense of today on house b6: a receipt with a 0.00 line posts but waits for review (the sync's own 3-day rule)
insert into public.transactions(property_id, txn_type, category, transaction_date, gross_amount, source, status)
values (pg_temp.id('b6'), 'expense', 'supplies', public.manila_today(), 5, 'manual', 'confirmed');
insert into public.inventory_receipt_drafts(id, property_id, created_by, vendor, purchased_on, total, status, receipt_sha256, lines)
values (pg_temp.id('dc'), pg_temp.id('b6'), pg_temp.id('04'), 'Zz D479 Shop', public.manila_today(), 20, 'scan_review', repeat('5', 64),
        '[{"line_no":1,"description":"Zz D479 Sponge"},{"line_no":2,"description":"Zz D479 free"}]'::jsonb),
       (pg_temp.id('dd'), pg_temp.id('b5'), pg_temp.id('04'), 'Zz D479 Shop', public.manila_today(), 100, 'scan_review', repeat('6', 64),
        '[{"line_no":1,"description":"Zz D479 Gas"}]'::jsonb);
select pg_temp.as_user(pg_temp.id('03'));
insert into _t select 'hold', public.receipt_scan_post_v1(pg_temp.id('dc'), jsonb_build_array(
    jsonb_build_object('line_no', 1, 'kind', 'stock', 'item_id', pg_temp.id('a6'), 'packs', 1, 'pack_size', 1, 'line_total', 20),
    jsonb_build_object('line_no', 2, 'kind', 'stock', 'item_id', pg_temp.id('a7'), 'packs', 1, 'pack_size', 1, 'line_total', 0)), '{"method":"cash"}'::jsonb, 'zz-d479-key-post-dc-1');
insert into _t select 'ctrl_new', public.receipt_scan_post_v1(pg_temp.id('dd'), jsonb_build_array(jsonb_build_object('line_no', 1, 'kind', 'new',
    'new_item', jsonb_build_object('name', ' zz d479 GAS ', 'category', 'Kitchen'), 'packs', 1, 'pack_size', 1, 'line_total', 100)), '{"method":"cash"}'::jsonb, 'zz-d479-key-post-dd-1');
reset role;
set constraints all immediate;
select is((select v ->> 'ok' from _t where k = 'hold') || '/' || (pg_temp.stock(pg_temp.id('dc'))).status, 'true/pending_review',
  '3-day hold: an unpriced line next to an unlinked supplies expense waits for review');
select is((select v ->> 'error' || '/' || (v ->> 'reason') || '/' || (v ->> 'line_no') from _t where k = 'ctrl_new'), 'bad_lines/controlled_item/1',
  'a new line that names a controlled item: the plain refusal, not a raw error');
select is(pg_temp.qty(pg_temp.id('a5')), 2::numeric, 'the controlled item stock is still untouched');

-- the file of the undone scan d1 is free for an expense again
update public.inventory_receipt_drafts set receipt_path = pg_temp.id('b1')::text || '/' || pg_temp.id('03')::text || '/' || pg_temp.id('f1')::text || '.jpg' where id = pg_temp.id('d1');
-- a schema-only reset (CI) has no buckets; rolled back with the test
insert into storage.buckets(id, name) values ('expense-receipts', 'expense-receipts') on conflict do nothing;
insert into storage.objects(bucket_id, name) select 'expense-receipts', d.receipt_path from public.inventory_receipt_drafts d where d.id = pg_temp.id('d1');
insert into public.staff_upload_hashes(path, sha256, uploaded_by) select d.receipt_path, repeat('7', 64), pg_temp.id('03') from public.inventory_receipt_drafts d where d.id = pg_temp.id('d1');
select set_config('request.jwt.claims', json_build_object('sub', pg_temp.id('03'), 'role', 'authenticated')::text, true);
select is((select public.s_expense_receipt_gate_v1(d.property_id, d.receipt_path, null) ->> 'ok' from public.inventory_receipt_drafts d where d.id = pg_temp.id('d1')), 'true',
  'an undone scan no longer holds its file (no receipt_in_use)');

select * from finish();
rollback;
