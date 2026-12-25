-- rs_rehearsal.sql: for the rehearsal on a restored copy of the live database ONLY (migration-rehearsal-on-host.sh runs it after the migration, with
-- CASCADE_REHEARSAL_PRE_SQL=rs-rehearsal-pre.sql). On the real records: the migration moves no row; the undo puts every function back; applying it again gives the same;
-- then one real stock item goes through the new path (wrong year, remembered match, the question, Add anyway, another day, undo). All in one transaction that is thrown away.
-- Prints no name, amount or number of a guest, a person or an order.
begin;
set local jit to off;
select plan(17);
create temp table _fp1 as select zz_rs.fp() fp;
select ok(not exists (select l from zz_rs.before_lines except select l from zz_rs.lines() l), 'the migration moved no stock, purchase, movement, draft, match or transaction');

-- the undo, word for word (undo-rs-db.sql)

drop function if exists public.inventory_receipt_confirm_v2(uuid, jsonb, date, text, boolean);
drop function if exists public.receipt_lookalike_v1(uuid);
drop function if exists public.s_receipt_lookalike_v1(public.inventory_receipt_drafts, date, jsonb);

do $g$
begin
  if exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'receipt_item_aliases' and column_name = 'forgotten_at') then
    delete from public.receipt_item_aliases where forgotten_at is not null;
  end if;
end $g$;

CREATE OR REPLACE FUNCTION public.s_inventory_receipt_confirm_core_v1(p_draft_id uuid, p_lines jsonb, p_purchased_on date, p_idempotency_key text, p_manual boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  d public.inventory_receipt_drafts%rowtype; v_uid uuid := auth.uid(); v_today date := public.manila_today();
  e jsonb; v_no integer; v_seen integer[] := '{}'; v_keep jsonb := '[]'::jsonb; v_ni jsonb; v_item uuid; v_qty numeric; v_dl jsonb; v_cost numeric;
  v_name text; v_cat text; v_unit text; v_cons boolean; v_sort integer; v_total numeric; v_date date; v_sid uuid; v_pid uuid; v_pids uuid[] := '{}';
  v_new jsonb := '[]'::jsonb; v_txn uuid; v_res jsonb; v_vendor text; v_bad boolean;
begin
  if v_uid is null then raise exception using errcode = '42501', message = 'authentication required'; end if;
  select * into d from public.inventory_receipt_drafts where id = p_draft_id for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if not (public.current_staff_authorized('report_supply', d.property_id)
          and (d.created_by = v_uid or public.current_staff_authorized('manage_inventory', d.property_id))) then
    return jsonb_build_object('ok', false, 'error', 'forbidden');
  end if;
  if p_idempotency_key is not null and char_length(p_idempotency_key) not between 16 and 160 then
    raise exception using errcode = '22023', message = 'idempotency key must be 16 to 160 characters';
  end if;
  -- the same confirm sent again (a retry after a lost answer) gets the first answer, never a second record
  if d.status = 'confirmed' and p_idempotency_key is not null and d.confirm_key = p_idempotency_key then
    return d.confirm_result || jsonb_build_object('replayed', true, 'draft_id', d.id);
  end if;
  if d.status <> 'draft' then return jsonb_build_object('ok', false, 'error', 'not_draft'); end if;
  if p_lines is null or jsonb_typeof(p_lines) <> 'array' or jsonb_array_length(p_lines) not between 1 and 100 then
    return jsonb_build_object('ok', false, 'error', 'bad_line', 'line_no', null);
  end if;
  v_date := coalesce(p_purchased_on, d.purchased_on, v_today);
  if v_date > v_today or v_date < v_today - 365 then
    if p_purchased_on is not null then raise exception using errcode = '22023', message = 'purchase date out of range'; end if;
    v_date := v_today;   -- a date the photo read badly falls back to today
  end if;

  -- 1. validate every line before anything is written
  for e in select value from jsonb_array_elements(p_lines) loop
    if jsonb_typeof(e) <> 'object' or coalesce(e ->> 'line_no', '') !~ '^[0-9]{1,6}$' then
      return jsonb_build_object('ok', false, 'error', 'bad_line', 'line_no', null);
    end if;
    v_no := (e ->> 'line_no')::integer;
    if v_no = any (v_seen) or not exists (select 1 from jsonb_array_elements(d.lines) l where l.value ->> 'line_no' = v_no::text)
       or coalesce(e ->> 'skip', 'false') not in ('true', 'false') then
      return jsonb_build_object('ok', false, 'error', 'bad_line', 'line_no', v_no);
    end if;
    v_seen := v_seen || v_no;
    if coalesce(e ->> 'skip', 'false') = 'true' then continue; end if;
    v_ni := e -> 'new_item';
    v_bad := case when coalesce(e ->> 'qty_units', '') ~ '^[0-9]{1,7}(\.[0-9]{1,2})?$' then (e ->> 'qty_units')::numeric <= 0 else true end
             or (coalesce(e ->> 'item_id', '') <> '') = (v_ni is not null and jsonb_typeof(v_ni) = 'object');
    if v_bad then
      return jsonb_build_object('ok', false, 'error', 'bad_line', 'line_no', v_no);
    end if;
    if coalesce(e ->> 'item_id', '') <> '' then
      v_bad := case when e ->> 'item_id' ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
                    then not exists (select 1 from public.inventory_items i where i.id = (e ->> 'item_id')::uuid and i.property_id = d.property_id and i.is_active)
                    else true end;
      if v_bad then
        return jsonb_build_object('ok', false, 'error', 'bad_line', 'line_no', v_no);
      end if;
    else
      if char_length(btrim(coalesce(v_ni ->> 'name', ''))) not between 2 and 80 or char_length(btrim(coalesce(v_ni ->> 'category', ''))) not between 1 and 60
         or char_length(btrim(coalesce(nullif(v_ni ->> 'unit', ''), 'pc'))) not between 1 and 20
         or coalesce(v_ni ->> 'is_consumable', 'true') not in ('true', 'false') then
        return jsonb_build_object('ok', false, 'error', 'bad_line', 'line_no', v_no);
      end if;
    end if;
    v_keep := v_keep || jsonb_build_array(e);
  end loop;
  if jsonb_array_length(v_keep) = 0 then return jsonb_build_object('ok', false, 'error', 'no_lines'); end if;

  -- 2. stock: one purchase row per kept line (items created first when the line names a new one)
  v_vendor := nullif(btrim(coalesce(d.vendor, '')), '');
  v_sid := public.s_inventory_supplier_resolve_v1(d.property_id, v_vendor);
  for e in select value from jsonb_array_elements(v_keep) order by (value ->> 'line_no')::integer loop
    v_no := (e ->> 'line_no')::integer;
    v_qty := (e ->> 'qty_units')::numeric;
    if coalesce(e ->> 'item_id', '') <> '' then
      v_item := (e ->> 'item_id')::uuid;
    else
      v_ni := e -> 'new_item';
      v_name := btrim(v_ni ->> 'name'); v_cat := btrim(v_ni ->> 'category'); v_unit := btrim(coalesce(nullif(v_ni ->> 'unit', ''), 'pc'));
      v_cons := coalesce((v_ni ->> 'is_consumable')::boolean, true);
      perform pg_advisory_xact_lock(hashtextextended('s84-item-create:' || d.property_id::text || ':' || lower(v_name), 0));
      select i.id into v_item from public.inventory_items i where i.property_id = d.property_id and i.is_active and lower(btrim(i.name)) = lower(v_name) limit 1;
      if v_item is null then
        select coalesce(max(i.sort_order), 0) + 1 into v_sort from public.inventory_items i where i.property_id = d.property_id;
        insert into public.inventory_items(property_id, name, category, unit, qty_on_hand, is_consumable, is_active, sort_order)
        values (d.property_id, v_name, v_cat, v_unit, 0, v_cons, true, v_sort) returning id into v_item;
        v_new := v_new || jsonb_build_array(jsonb_build_object('line_no', v_no, 'item_id', v_item));
      end if;
    end if;
    -- PHP per base unit = what the receipt line cost / the units the person confirmed (null when the receipt had no price for the line)
    select l.value into v_dl from jsonb_array_elements(d.lines) l where l.value ->> 'line_no' = v_no::text;
    v_cost := case when coalesce(v_dl ->> 'unit_cost', '') ~ '^[0-9]+(\.[0-9]+)?$'
                   then round(coalesce(nullif(v_dl ->> 'qty', '')::numeric, 1) * (v_dl ->> 'unit_cost')::numeric / v_qty, 4) end;
    v_pid := public.s_inventory_receipt_apply_v1(v_item, v_qty, v_cost, v_vendor, v_sid, v_date, d.receipt_path, d.id);
    v_pids := v_pids || v_pid;
  end loop;

  -- 3. ONE pending_review expense carrying the receipt path and the server-held total (never income)
  if not p_manual then
  v_total := coalesce(d.total, (select sum(coalesce(nullif(l.value ->> 'qty', '')::numeric, 1) * (l.value ->> 'unit_cost')::numeric)
                                  from jsonb_array_elements(d.lines) l where coalesce(l.value ->> 'unit_cost', '') ~ '^[0-9]+(\.[0-9]+)?$'), 0);
  insert into public.transactions(property_id, txn_type, category, status, source, transaction_date, gross_amount, payee_name, receipt_image_path, logged_by, notes, ocr_raw)
  values (d.property_id, 'expense', 'supplies', 'pending_review', 'ocr', v_date, round(v_total, 2), v_vendor, d.receipt_path, 'staff app',
          'Supply receipt added by staff from the app', jsonb_build_object('draft_id', d.id, 'source', 'staff_supply_receipt'))
  returning id into v_txn;
  end if;

  -- 4. one plain notice for owner and admin (a Follow-ups task, D-218): what happened, who acts, no amount
  perform public.system_task_open_v1(d.property_id, 'receipt_review', d.id::text,
    case when p_manual then 'Staff supply added without a receipt' else 'Staff receipt to review' end || coalesce(': ' || left(public.staff_redact_v1(v_vendor), 80), ''),
    case when p_manual then 'Staff added ' || cardinality(v_pids) || ' supply item(s) by hand, with no receipt photo. Check the stock in Inventory.'
         else 'Staff added ' || cardinality(v_pids) || ' supply item(s) from a receipt. The expense waits in Finance as pending review; an owner or admin checks it.' end, 'normal');

  v_res := jsonb_build_object('ok', true, 'purchase_count', cardinality(v_pids), 'new_items', v_new, 'undo_token', d.id::text);
  if p_manual then v_res := v_res || jsonb_build_object('draft_id', d.id); end if;
  update public.inventory_receipt_drafts
     set status = 'confirmed', confirmed_at = now(), purchased_on = v_date, purchase_ids = v_pids, transaction_id = v_txn, confirm_key = p_idempotency_key, confirm_result = v_res
   where id = d.id;
  -- retention (ML-06): an unconfirmed or cancelled draft older than 30 days goes (its photo stays in storage)
  delete from public.inventory_receipt_drafts x where x.status in ('draft', 'cancelled') and x.created_at < now() - interval '30 days';
  return v_res;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.inventory_receipt_undo_v1(p_draft_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  d public.inventory_receipt_drafts%rowtype; v_uid uuid := auth.uid(); v_pid uuid; pu public.inventory_purchases%rowtype; i public.inventory_items%rowtype;
  m public.inventory_stock_movements%rowtype; v_status text; v_after numeric;
begin
  if v_uid is null then raise exception using errcode = '42501', message = 'authentication required'; end if;
  select * into d from public.inventory_receipt_drafts where id = p_draft_id for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if not (public.current_staff_authorized('manage_inventory', d.property_id)
          or (public.current_staff_authorized('report_supply', d.property_id) and d.created_by = v_uid and d.confirmed_at > now() - interval '24 hours')) then
    return jsonb_build_object('ok', false, 'error', 'forbidden');
  end if;
  if d.status <> 'confirmed' then return jsonb_build_object('ok', false, 'error', 'not_confirmed'); end if;
  if d.transaction_id is not null then
    select t.status into v_status from public.transactions t where t.id = d.transaction_id for update;
    if v_status is not null and v_status not in ('pending_review', 'void') then return jsonb_build_object('ok', false, 'error', 'already_reviewed'); end if;
  end if;
  -- lock every item once, then check the SUMMED quantity per controlled item (a repeated item must not abort the undo) before any purchase is reversed
  perform 1 from public.inventory_items x where x.id in (select p.item_id from public.inventory_purchases p where p.id = any (coalesce(d.purchase_ids, '{}'::uuid[]))) order by x.id for update;
  if exists (select 1 from (select p.item_id, sum(p.qty) q from public.inventory_purchases p where p.id = any (coalesce(d.purchase_ids, '{}'::uuid[])) group by p.item_id) s
               join public.inventory_items it on it.id = s.item_id
              where it.movement_controlled_at is not null
                and (it.qty_on_hand < s.q or (select mm.quantity_after from public.inventory_stock_movements mm where mm.item_id = it.id order by mm.sequence_no desc limit 1) is distinct from it.qty_on_hand)) then
    return jsonb_build_object('ok', false, 'error', 'stock_moved');
  end if;
  foreach v_pid in array coalesce(d.purchase_ids, '{}'::uuid[]) loop
    select * into pu from public.inventory_purchases where id = v_pid;
    if not found then continue; end if;
    select * into i from public.inventory_items where id = pu.item_id for update;
    if i.movement_controlled_at is not null then
      v_after := i.qty_on_hand - pu.qty;
      insert into public.inventory_stock_movements(item_id, property_id, kind, quantity_before, quantity_after, reason, actor_user_id, idempotency_key)
      values (i.id, i.property_id, 'adjustment', i.qty_on_hand, v_after, 'Undo of a staff receipt', v_uid, 'stk-undo-rcpt-' || replace(pu.id::text, '-', ''));
      update public.inventory_items set qty_on_hand = v_after where id = i.id;
    else
      update public.inventory_items set qty_on_hand = greatest(0, coalesce(qty_on_hand, 0) - pu.qty) where id = i.id;   -- legacy clamp, as record_inventory_usage
    end if;
    delete from public.inventory_purchases where id = pu.id;
  end loop;
  -- put back the unit cost the items had before this receipt (non-controlled items only: the receipt set it there)
  update public.inventory_items it set unit_cost = (d.unit_cost_before -> it.id::text ->> 'b')::numeric
   where d.unit_cost_before is not null and d.unit_cost_before ? it.id::text and it.movement_controlled_at is null
     and it.unit_cost is not distinct from (d.unit_cost_before -> it.id::text ->> 's')::numeric; -- a newer receipt's cost is left alone
  if d.transaction_id is not null then
    update public.transactions set status = 'void' where id = d.transaction_id and status = 'pending_review';
  end if;
  update public.follow_up_tasks set status = 'done', completed_at = now(), completion_note = 'The staff receipt was undone.', updated_at = now(), version = version + 1
   where idempotency_key = 'system:receipt_review:' || d.id::text and status in ('open', 'in_progress');
  update public.inventory_receipt_drafts set status = 'cancelled', purchase_ids = null, transaction_id = null, unit_cost_before = null where id = d.id;
  return jsonb_build_object('ok', true);
end;
$function$
;

CREATE OR REPLACE FUNCTION public.inventory_receipt_draft_v1(p_draft_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare d public.inventory_receipt_drafts%rowtype; v_fin boolean; v_lines jsonb;
begin
  if auth.uid() is null then raise exception using errcode = '42501', message = 'authentication required'; end if;
  select * into d from public.inventory_receipt_drafts where id = p_draft_id;
  if not found or left(d.status, 5) = 'scan_' then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if not (public.current_staff_authorized('report_supply', d.property_id)
          and (d.created_by = auth.uid() or public.current_staff_authorized('manage_inventory', d.property_id))) then
    return jsonb_build_object('ok', false, 'error', 'forbidden');
  end if;
  v_fin := public.current_staff_authorized('read_finance', d.property_id);
  select coalesce(jsonb_agg(
           jsonb_build_object('line_no', (l.value ->> 'line_no')::integer, 'description', case when v_fin then l.value ->> 'description'
                                                else nullif(btrim(regexp_replace(regexp_replace(l.value ->> 'description', '(\u20b1|\m(PHP|P)\.?)\s*[0-9][0-9,]*(\.[0-9]+)?', '', 'gi'), '(^|\s|@)[0-9][0-9,]*\.[0-9]{1,2}\M', '\1', 'g')), '') end, 'qty', l.value -> 'qty',
                              'match', case when it.id is null then null
                                            else jsonb_build_object('item_id', it.id, 'name', it.name, 'unit', it.unit, 'photo_path', it.photo_path) end)
           || case when v_fin then jsonb_build_object('unit_cost', l.value -> 'unit_cost') else '{}'::jsonb end
           order by (l.value ->> 'line_no')::integer), '[]'::jsonb)
    into v_lines
    from jsonb_array_elements(d.lines) l
    left join public.inventory_items it on it.id = nullif(l.value ->> 'match_item_id', '')::uuid and it.property_id = d.property_id;
  return jsonb_build_object('ok', true, 'draft',
    jsonb_build_object('id', d.id, 'vendor', d.vendor, 'purchased_on', d.purchased_on, 'receipt_path', d.receipt_path, 'status', d.status, 'lines', v_lines)
    || case when v_fin then jsonb_build_object('total', d.total) else '{}'::jsonb end);
end;
$function$
;

CREATE OR REPLACE FUNCTION public.s_d479_scan_post_core_v1(p_draft_id uuid, p_lines jsonb, p_payment jsonb, p_key text, p_use_today boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  d public.inventory_receipt_drafts%rowtype; v_chk jsonb; v_dup jsonb; v_today date := public.manila_today(); v_date date; v_prop uuid; v_vendor text; v_meth text; v_l4 text; v_auto boolean;
  e jsonb; r record; it public.inventory_items%rowtype; v_no integer; v_kind text; v_item uuid; v_ni jsonb; v_name text; v_sort integer; v_units numeric; v_upp numeric; v_cpacks numeric; v_tot numeric;
  v_res jsonb; v_before numeric; v_after numeric; v_pid uuid; v_pids uuid[] := '{}'; v_ucb jsonb := '{}'::jsonb; v_newi jsonb := '[]'::jsonb; v_desc text; v_norm text;
  v_stock_total numeric := 0; v_exp_total numeric := 0; v_stock_id uuid; v_stock_status text; v_exp_ids uuid[] := '{}'; v_n integer := 0; v_row jsonb; v_sr public.transactions%rowtype;
  v_meta jsonb; v_out jsonb; v_inc boolean; v_pend boolean;
begin
  select * into d from public.inventory_receipt_drafts where id = p_draft_id;
  if not found then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  v_chk := public.s_d479_scan_check_v1(d, p_lines, p_payment, true);
  if (v_chk ->> 'ok')::boolean is not true then return v_chk; end if;
  v_dup := public.s_d479_scan_dup_v1(d);
  if v_dup is not null then return v_dup; end if;
  v_prop := d.property_id; v_vendor := nullif(btrim(coalesce(d.vendor, '')), '');
  v_meth := v_chk ->> 'method'; v_l4 := v_chk ->> 'card_last4'; v_auto := (v_chk ->> 'auto')::boolean;
  v_date := case when p_use_today then v_today else coalesce(d.purchased_on, v_today) end;
  if v_date > v_today or v_date < v_today - 365 then v_date := v_today; end if;   -- a date the photo read badly falls back to today (as the staff receipt does)
  v_meta := jsonb_strip_nulls(jsonb_build_object('card_last4', v_l4, 'receipt_sha256', d.receipt_sha256, 'scan_draft_id', d.id) || case when v_auto then jsonb_build_object('scan_auto', true) else '{}'::jsonb end);

  begin
    -- stock lines: the private core, one purchase per line, key scan:<draft>:g<n>
    for e in select value from jsonb_array_elements(v_chk -> 'lines') order by (value ->> 'line_no')::integer loop
      v_kind := e ->> 'kind';
      if v_kind not in ('stock', 'new') then continue; end if;
      v_no := (e ->> 'line_no')::integer;
      v_tot := (e ->> 'line_total')::numeric;
      if v_kind = 'stock' then
        v_item := (e ->> 'item_id')::uuid;
      else
        v_ni := e -> 'new_item'; v_name := v_ni ->> 'name';
        perform pg_advisory_xact_lock(hashtextextended('s84-item-create:' || v_prop::text || ':' || lower(v_name), 0));
        select i.id into v_item from public.inventory_items i where i.property_id = v_prop and i.is_active and lower(btrim(i.name)) = lower(v_name) limit 1;
        if v_item is null then
          select coalesce(max(i.sort_order), 0) + 1 into v_sort from public.inventory_items i where i.property_id = v_prop;
          insert into public.inventory_items(property_id, name, category, unit, qty_on_hand, is_consumable, is_active, sort_order)
          values (v_prop, v_name, v_ni ->> 'category', v_ni ->> 'unit', 0, true, true, v_sort) returning id into v_item;
          v_newi := v_newi || jsonb_build_array(jsonb_build_object('line_no', v_no, 'item_id', v_item));
        end if;
      end if;
      select * into it from public.inventory_items where id = v_item for update;
      v_units := round((e ->> 'packs')::numeric * (e ->> 'pack_size')::numeric, 2);
      v_upp := coalesce(nullif(it.units_per_purchase, 0), 1);
      v_cpacks := v_units / v_upp;       -- the core multiplies back by the item's units per pack, so the stock rises by exactly v_units
      v_before := it.unit_cost;
      v_res := public.s_d479_inventory_receipt_core_v1(v_item, v_cpacks, case when v_tot > 0 then v_tot / v_cpacks end, v_vendor, v_date, d.receipt_path, null,
                                                       'scan:' || d.id::text || ':g' || v_no::text, null, null);
      if (v_res ->> 'ok')::boolean is not true then raise exception using errcode = 'D4790', message = 'stock_failed:' || coalesce(v_res ->> 'reason', 'line ' || v_no::text); end if;
      v_pid := (v_res ->> 'purchaseId')::uuid;
      v_pids := v_pids || v_pid;
      v_stock_total := v_stock_total + v_tot;
      -- the unit cost the receipt set, for the undo (non-controlled items only: the receipt sets the cost there; same shape as the staff receipt's unit_cost_before)
      select x.unit_cost into v_after from public.inventory_items x where x.id = v_item;
      if v_tot > 0 and it.movement_controlled_at is null then
        v_ucb := v_ucb || jsonb_build_object(v_item::text, jsonb_build_object('b', coalesce(v_ucb -> v_item::text -> 'b', to_jsonb(v_before)), 's', v_after));
      end if;
      -- "Remember this name": the receipt text -> this item, with the pack size when the receipt counts packs
      if coalesce((e ->> 'remember')::boolean, false) then
        select l.value ->> 'description' into v_desc from jsonb_array_elements(d.lines) l where l.value ->> 'line_no' = v_no::text limit 1;
        v_norm := public.s_d479_alias_norm_v1(v_desc);
        if v_norm <> '' then
          insert into public.receipt_item_aliases(property_id, alias_norm, item_id, pack_factor, created_by)
          values (v_prop, left(v_norm, 200), v_item, case when (e ->> 'pack_size')::numeric > 1 then (e ->> 'pack_size')::numeric end, auth.uid())
          on conflict (property_id, alias_norm) do update set item_id = excluded.item_id, pack_factor = excluded.pack_factor, created_by = excluded.created_by;
        end if;
      end if;
    end loop;

    if cardinality(v_pids) > 0 then
      -- F1: the s134 sync is a deferred constraint trigger. Fire it now so the one ledger row exists, set what the sync does not know, then defer again.
      set constraints public.s134_stock_expense_sync immediate;
      select * into v_sr from public.transactions t
       where t.property_id = v_prop and t.external_ref = 'stock:rcpt:scan:' || d.id::text and t.txn_type = 'expense' and t.status <> 'void' order by t.created_at, t.id limit 1 for update;
      if found then
        v_stock_id := v_sr.id;
        perform public.admin_audit_context_v1('receipt scan', null, null);
        -- F10: the sync adds qty x unit cost (rounded to 4 decimals per unit); the person's line totals are exact to the centavo, so the row carries their sum
        -- a line the person priced at 0.00 (a free promo pack), or at a price that rounds to 0.0000 a unit, leaves the sync with an "incomplete" group (pending_review, s134_incomplete).
        -- The person's line totals ARE the full amount, so the row ends as a fully priced receipt's row does: complete, and confirmed unless the sync's own 3-day rule (an unlinked
        -- supplies / maintenance / repairs expense nearby) would hold it. Still sync-owned: s134_amount = gross_amount.
        v_inc := coalesce(v_sr.ocr_raw ->> 's134_incomplete', 'false') = 'true';
        v_pend := v_inc and exists (select 1 from public.transactions o
                   where o.property_id = v_prop and o.txn_type = 'expense' and o.status <> 'void' and o.category in ('supplies', 'maintenance', 'repairs') and o.id <> v_sr.id
                     and o.source not in ('airbnb', 'airbnb_email') and abs(o.transaction_date - v_sr.transaction_date) <= 3
                     and not exists (select 1 from public.inventory_purchases ip where ip.transaction_id = o.id));
        update public.transactions set payment_method = v_meth, updated_at = now(),
               gross_amount = case when v_stock_total > 0 then v_stock_total else gross_amount end,
               status = case when v_inc and not v_pend then 'confirmed' else status end,
               ocr_raw = coalesce(ocr_raw, '{}'::jsonb) || v_meta || case when v_stock_total > 0 then jsonb_build_object('s134_amount', v_stock_total) else '{}'::jsonb end
                         || case when v_inc then jsonb_build_object('s134_incomplete', false, 's134_auto', not v_pend) else '{}'::jsonb end
         where id = v_stock_id returning status into v_stock_status;
        perform public.admin_audit_context_v1('', null, null);
      elsif v_stock_total > 0 then
        raise exception using errcode = 'D4790', message = 'stock_row_missing';
      end if;
      set constraints public.s134_stock_expense_sync deferred;
    end if;

    -- expense-only lines (F5, F6): AFTER the sync, one row per category, no file, the note names the stock row
    for r in select x ->> 'category_slug' slug, (x ->> 'category_id')::uuid cid, sum((x ->> 'line_total')::numeric) amt
               from jsonb_array_elements(v_chk -> 'lines') x where x ->> 'kind' = 'expense' group by 1, 2 order by 1, 2 loop
      v_n := v_n + 1;
      v_row := public.admin_save_transaction_v2(v_prop, jsonb_build_object('txn_type', 'expense', 'category', r.slug, 'transaction_date', to_char(v_date, 'YYYY-MM-DD'), 'gross_amount', r.amt,
                 'payee_name', left(v_vendor, 200), 'payment_method', v_meth, 'status', 'confirmed',
                 'notes', 'Scanned receipt' || coalesce(' from ' || left(v_vendor, 80), '') || case when v_stock_id is not null then '. The stock items are in expense ' || left(v_stock_id::text, 8) else '' end),
                 'scan:' || d.id::text || ':e' || v_n::text);
      if (v_row ->> 'ok')::boolean is not true then raise exception using errcode = 'D4790', message = 'expense_failed:' || coalesce(v_row ->> 'error', 'unknown'); end if;
      v_exp_ids := v_exp_ids || (v_row ->> 'id')::uuid;
      v_exp_total := v_exp_total + r.amt;
      perform public.admin_audit_context_v1('receipt scan', null, null);
      update public.transactions set ocr_raw = coalesce(ocr_raw, '{}'::jsonb) || v_meta, updated_at = now() where id = (v_row ->> 'id')::uuid;
      perform public.admin_audit_context_v1('', null, null);
    end loop;

    v_out := jsonb_build_object('ok', true, 'status', 'scan_posted', 'stock_txn_id', v_stock_id, 'stock_txn_status', v_stock_status, 'expense_txn_ids', to_jsonb(v_exp_ids),
                                'stock_total', v_stock_total, 'expense_total', v_exp_total, 'replay', false, 'new_items', v_newi);
    update public.inventory_receipt_drafts
       set status = 'scan_posted', paid = true, payment_method = v_meth, card_last4 = v_l4, purchased_on = v_date, confirmed_at = now(),
           purchase_ids = case when cardinality(v_pids) > 0 then v_pids end, unit_cost_before = case when v_ucb = '{}'::jsonb then null else v_ucb end,
           transaction_id = coalesce(v_stock_id, v_exp_ids[1]), confirm_key = p_key, confirm_result = v_out
     where id = d.id;
    return v_out;
  exception when sqlstate 'D4790' then
    return jsonb_build_object('ok', false, 'error', split_part(sqlerrm, ':', 1))
           || case when position(':' in sqlerrm) > 0 then jsonb_build_object('detail', substr(sqlerrm, position(':' in sqlerrm) + 1)) else '{}'::jsonb end;
  end;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.receipt_scan_undo_v1(p_draft_id uuid, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  d public.inventory_receipt_drafts%rowtype; v_uid uuid := auth.uid(); v_reason text := btrim(coalesce(p_reason, '')); v_pid uuid; pu public.inventory_purchases%rowtype; i public.inventory_items%rowtype;
  v_after numeric; v_ids uuid[] := '{}'; v_t uuid; v_voided uuid[] := '{}';
begin
  if v_uid is null then raise exception using errcode = '42501', message = 'authentication required'; end if;
  select * into d from public.inventory_receipt_drafts where id = p_draft_id for update;
  if not found or left(d.status, 5) <> 'scan_' then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if not public.current_staff_authorized('approve_payment', d.property_id) then return jsonb_build_object('ok', false, 'error', 'forbidden'); end if;
  if char_length(v_reason) not between 3 and 200 then return jsonb_build_object('ok', false, 'error', 'reason_required'); end if;
  if d.status <> 'scan_posted' then return jsonb_build_object('ok', false, 'error', 'bad_status'); end if;
  -- lock every item once, then check the SUMMED quantity per controlled item before any purchase is reversed (as the staff undo does)
  perform 1 from public.inventory_items x where x.id in (select p.item_id from public.inventory_purchases p where p.id = any (coalesce(d.purchase_ids, '{}'::uuid[]))) order by x.id for update;
  if exists (select 1 from (select p.item_id, sum(p.qty) q from public.inventory_purchases p where p.id = any (coalesce(d.purchase_ids, '{}'::uuid[])) group by p.item_id) s
               join public.inventory_items it on it.id = s.item_id
              where it.movement_controlled_at is not null
                and (it.qty_on_hand < s.q or (select mm.quantity_after from public.inventory_stock_movements mm where mm.item_id = it.id order by mm.sequence_no desc limit 1) is distinct from it.qty_on_hand)) then
    return jsonb_build_object('ok', false, 'error', 'stock_moved');
  end if;
  foreach v_pid in array coalesce(d.purchase_ids, '{}'::uuid[]) loop
    select * into pu from public.inventory_purchases where id = v_pid;
    if not found then continue; end if;
    select * into i from public.inventory_items where id = pu.item_id for update;
    if i.movement_controlled_at is not null then
      v_after := i.qty_on_hand - pu.qty;
      insert into public.inventory_stock_movements(item_id, property_id, kind, quantity_before, quantity_after, reason, actor_user_id, idempotency_key)
      values (i.id, i.property_id, 'adjustment', i.qty_on_hand, v_after, 'Undo of a scanned receipt', v_uid, 'stk-undo-rcpt-' || replace(pu.id::text, '-', ''));
      update public.inventory_items set qty_on_hand = v_after where id = i.id;
    else
      update public.inventory_items set qty_on_hand = greatest(0, coalesce(qty_on_hand, 0) - pu.qty) where id = i.id;   -- legacy clamp, as the staff undo
    end if;
    delete from public.inventory_purchases where id = pu.id;
  end loop;
  -- the unit cost the items had before this receipt (only while no newer receipt changed it)
  update public.inventory_items it set unit_cost = (d.unit_cost_before -> it.id::text ->> 'b')::numeric
   where d.unit_cost_before is not null and d.unit_cost_before ? it.id::text and it.movement_controlled_at is null
     and it.unit_cost is not distinct from (d.unit_cost_before -> it.id::text ->> 's')::numeric;
  -- void only the rows this post created (ML-79): the stock row and each expense-only row named in the stored result
  v_ids := array_remove(array[public.try_uuid(d.confirm_result ->> 'stock_txn_id')], null);
  if jsonb_typeof(d.confirm_result -> 'expense_txn_ids') = 'array' then
    v_ids := v_ids || coalesce((select array_agg(u) from (select public.try_uuid(x) u from jsonb_array_elements_text(d.confirm_result -> 'expense_txn_ids') x) y where u is not null), '{}'::uuid[]);
  end if;
  foreach v_t in array v_ids loop
    if exists (select 1 from public.transactions t where t.id = v_t and t.property_id = d.property_id) and public.s_txn_void_core_v1(v_t, 'receipt scan undone: ' || v_reason, 'receipt scan undone', false) then
      v_voided := v_voided || v_t;
    end if;
  end loop;
  update public.inventory_receipt_drafts set status = 'scan_undone', purchase_ids = null, unit_cost_before = null,
         confirm_result = coalesce(confirm_result, '{}'::jsonb) || jsonb_build_object('undone_at', now(), 'undone_reason', v_reason)
   where id = d.id;
  return jsonb_build_object('ok', true, 'status', 'scan_undone', 'voided_txn_ids', to_jsonb(v_voided));
end;
$function$
;

-- the ledger row of the release
do $$ begin
  if to_regclass('supabase_migrations.schema_migrations') is not null then
    execute $q$delete from supabase_migrations.schema_migrations where version = '20270206000550'$q$;
  end if;
end $$;

select is(zz_rs.fp(), (select fp from zz_rs.before_fp), 'after the undo every function, grant, table, index, policy and trigger is as before the release');
select ok(not exists (select l from zz_rs.before_lines except select l from zz_rs.lines() l), 'and no row moved');
\i /work/migrations/20270206000550_receipt_stock_memory.sql
select is(zz_rs.fp(), (select fp from _fp1), 'applied again: the same as after the first time');
select ok(not exists (select l from zz_rs.before_lines except select l from zz_rs.lines() l), 'and no row moved');

-- one real item, as the owner. A price nobody pays (12345.67) keeps it apart from the real purchases.
create temp table _w as select p.user_id uid, i.id item, i.property_id prop, i.qty_on_hand q0, i.unit_cost c0 from public.staff_access_profiles p, public.inventory_items i
  where p.role = 'owner' and p.disabled_at is null and i.is_active and coalesce(i.qty_on_hand, 0) >= 1 and i.property_id is not null order by p.user_id, i.id limit 1;
select is((select count(*)::int from _w), 1, 'there is an owner and a stock item to try with');
insert into auth.users(id, email) select uid, 'zz-rehearsal@example.invalid' from _w on conflict (id) do nothing;
create function pg_temp.draft(p_n int, p_on date) returns uuid language sql as $$
  insert into public.inventory_receipt_drafts(id, property_id, created_by, receipt_path, vendor, purchased_on, total, lines)
  select ('d7300000-0000-4000-8000-00000000000' || p_n)::uuid, prop, uid, 'zz/rs' || p_n || '.jpg', 'Zz rehearsal', p_on, 12345.67,
         jsonb_build_array(jsonb_build_object('line_no', 1, 'description', 'ZZ REHEARSAL ITEM 1 + 1', 'qty', 1, 'pack_size', 2, 'unit_cost', 12345.67, 'match_item_id', null, 'match_score', 0)) from _w returning id $$;
create temp table _d as select n, pg_temp.draft(n, case when n = 1 then public.manila_today() - 1096 when n = 5 then public.manila_today() - 1 else public.manila_today() end) id from generate_series(1, 5) n;
create function pg_temp.go(p_n int, p_on date, p_any boolean default false) returns jsonb language sql as $$
  select public.inventory_receipt_confirm_v2((select id from _d where n = p_n), (select jsonb_build_array(jsonb_build_object('line_no', 1, 'item_id', item, 'qty_units', 2)) from _w), p_on, 'zz-rs-rehearsal-key-' || p_n, p_any) $$;
create function pg_temp.q() returns numeric language sql as $$ select i.qty_on_hand from public.inventory_items i join _w on _w.item = i.id $$;
select set_config('request.jwt.claims', (select json_build_object('sub', uid, 'role', 'authenticated', 'aal', 'aal2', 'iat', extract(epoch from now())::bigint)::text from _w), true) is not null as signed_in \gset
select is((select public.inventory_receipt_confirm_v1(id, (select jsonb_build_array(jsonb_build_object('line_no', 1, 'item_id', item, 'qty_units', 2)) from _w), public.manila_today() - 1096, 'zz-rs-rehearsal-key-old') ->> 'ok' from _d where n = 1),
          'true', 'today''s app with a year read three years early: saved now');
select is((select purchased_at from public.inventory_purchases where id = (select purchase_ids[1] from public.inventory_receipt_drafts where id = (select id from _d where n = 1))), public.manila_today(), 'booked as today');
select is(pg_temp.q(), (select q0 + 2 from _w), 'stock up by 2');
select is(pg_temp.go(2, public.manila_today()) -> 'earlier' ->> 'kind', 'item', 'the same item, price and day: it asks');
select is(pg_temp.q(), (select q0 + 2 from _w), 'asking adds nothing');
select is(pg_temp.go(2, public.manila_today(), true) ->> 'ok', 'true', 'Add anyway adds it');
select is(pg_temp.go(5, public.manila_today() - 1) ->> 'ok', 'true', 'the same item at the same price on another day: no question');
select is((select item_id from public.receipt_item_aliases where alias_norm = public.s_d479_alias_norm_v1('ZZ REHEARSAL ITEM 1 + 1') and forgotten_at is null), (select item from _w), 'the match is remembered');
select ok((select bool_and(public.inventory_receipt_undo_v1(id) ->> 'ok' = 'true') from (select id from _d where n in (1, 2, 5) order by n desc) x), 'all three are undone');
select is(pg_temp.q(), (select q0 from _w), 'stock is back');
select ok((select forgotten_at is not null from public.receipt_item_aliases where alias_norm = public.s_d479_alias_norm_v1('ZZ REHEARSAL ITEM 1 + 1')), 'and the match is asked again');
select * from finish();
rollback;
