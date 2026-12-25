-- Release receipt_stock_memory_20270206. A receipt adds the right items to stock once, and the app remembers each match (Lloyd, 25 Dec 2026).
-- 1. BUG   Report supply sent the draft's own purchase date back to inventory_receipt_confirm_v1. When the photo read gave a wrong year (2023 for 2026) the core raised 22023
--          "purchase date out of range" and nothing was saved. The core now raises only for a date a person typed; a badly read one falls back to today, as it always did with no date.
-- 2. MEMORY  inventory_receipt_confirm_v2 stores receipt text -> item + units per counted piece in receipt_item_aliases (made by D-479) for every line the person kept.
--          Undo forgets those lines (forgotten_at), so a wrong match is asked again.
-- 3. DOUBLE ENTRY  s_receipt_lookalike_v1: same photo, same order or parcel number, or (when no such number tells them apart) same item, price and day. It never blocks: p_add_anyway adds it.
--          The same item at the same price on another day, or with another order number, is a new purchase and is not questioned.
-- COLUMNS   inventory_receipt_drafts.order_no, .tracking_no, .photo_sha256 (staff supply photos; receipt_sha256 stays for scans, whose limits and checks count on it being null here);
--           receipt_item_aliases.forgotten_at, .pack_read (the pack size printed when it was confirmed: a line goes in by itself only while the receipt reads the same way).
-- PATCHED   (md5 guarded) s_inventory_receipt_confirm_core_v1, inventory_receipt_undo_v1, inventory_receipt_draft_v1, s_d479_scan_post_core_v1, receipt_scan_undo_v1.
-- NEW       inventory_receipt_confirm_v2, receipt_lookalike_v1 (authenticated); s_receipt_lookalike_v1 (private).
-- No begin/commit here: scripts/migrations/apply-release-on-host.sh wraps the file. Rollback: supabase/rollbacks/20270206_receipt_stock_memory.sql.

-- 1. columns ----------------------------------------------------------------------------------------------------------------------------------------------------------
alter table public.inventory_receipt_drafts add column if not exists order_no text check (order_no is null or order_no ~ '^[A-Z0-9]{4,40}$');
alter table public.inventory_receipt_drafts add column if not exists tracking_no text check (tracking_no is null or tracking_no ~ '^[A-Z0-9]{4,40}$');
alter table public.inventory_receipt_drafts add column if not exists photo_sha256 text check (photo_sha256 is null or photo_sha256 ~ '^[0-9a-f]{64}$');
alter table public.receipt_item_aliases add column if not exists forgotten_at timestamptz;
alter table public.receipt_item_aliases add column if not exists pack_read numeric check (pack_read is null or pack_read > 0);
comment on column public.inventory_receipt_drafts.order_no is 'Order, invoice or receipt number read from the photo, capitals and digits only. Tells a second photo of one order from a new order.';
comment on column public.inventory_receipt_drafts.tracking_no is 'Parcel number read from the photo, capitals and digits only.';
comment on column public.inventory_receipt_drafts.photo_sha256 is 'SHA-256 (hex) of a staff supply photo. Scans use receipt_sha256.';
comment on column public.receipt_item_aliases.pack_read is 'The pack size read from the receipt when a person confirmed this match (null = none printed).';
comment on column public.receipt_item_aliases.forgotten_at is 'Set when the receipt that used this match was undone: readers skip the row until a person confirms it again.';

-- 2. patches ----------------------------------------------------------------------------------------------------------------------------------------------------------
do $g$
declare v_src text; v_new text; v_old text; v_rep text;
begin
  -- 2a. the core: only a date a person chose is refused
  select replace(p.prosrc, chr(13), '') into v_src from pg_proc p where p.oid = to_regprocedure('public.s_inventory_receipt_confirm_core_v1(uuid,jsonb,date,text,boolean)');
  if md5(v_src) is distinct from '6f1e7dc8c1dc43cd6dfb9cf2f92f9af9' then raise exception 'receipt_stock_memory: s_inventory_receipt_confirm_core_v1 is not the s110 body (md5 %)', md5(v_src) using errcode = '55000'; end if;
  v_old := 'if p_purchased_on is not null then raise exception using errcode = ''22023'', message = ''purchase date out of range''; end if;';
  v_rep := 'if p_purchased_on is not null and (p_manual or p_purchased_on is distinct from d.purchased_on) then raise exception using errcode = ''22023'', message = ''purchase date out of range''; end if;';
  v_new := replace(v_src, v_old, v_rep);
  if length(v_new) - length(v_src) <> length(v_rep) - length(v_old) then raise exception 'receipt_stock_memory: the date line of the receipt core is not there exactly once' using errcode = '55000'; end if;
  execute format($e$create or replace function public.s_inventory_receipt_confirm_core_v1(p_draft_id uuid, p_lines jsonb, p_purchased_on date, p_idempotency_key text, p_manual boolean)
    returns jsonb language plpgsql security definer set search_path = '' as %L$e$, v_new);

  -- 2b. the undo: forget the matches this receipt used
  select replace(p.prosrc, chr(13), '') into v_src from pg_proc p where p.oid = to_regprocedure('public.inventory_receipt_undo_v1(uuid)');
  if md5(v_src) is distinct from '589b583719a611445fcd88a6c1badf92' then raise exception 'receipt_stock_memory: inventory_receipt_undo_v1 is not the s110 body (md5 %)', md5(v_src) using errcode = '55000'; end if;
  v_old := '  update public.inventory_receipt_drafts set status = ''cancelled'', purchase_ids = null, transaction_id = null, unit_cost_before = null where id = d.id;';
  v_rep := E'  -- the matches this receipt used are asked again next time\n  update public.receipt_item_aliases a set forgotten_at = now()\n   where a.property_id = d.property_id and a.forgotten_at is null and d.receipt_path is not null\n     and a.alias_norm in (select unnest(array[public.s_d479_alias_norm_v1(l.value ->> ''description''), l.value ->> ''match_alias'']) from jsonb_array_elements(d.lines) l);\n' || v_old;
  v_new := replace(v_src, v_old, v_rep);
  if length(v_new) - length(v_src) <> length(v_rep) - length(v_old) then raise exception 'receipt_stock_memory: the last line of the receipt undo is not there exactly once' using errcode = '55000'; end if;
  execute format($e$create or replace function public.inventory_receipt_undo_v1(p_draft_id uuid)
    returns jsonb language plpgsql security definer set search_path = '' as %L$e$, v_new);

  -- 2c. the staff reader: is the match a remembered one, how many units one counted piece holds, and may the line go in by itself
  select replace(p.prosrc, chr(13), '') into v_src from pg_proc p where p.oid = to_regprocedure('public.inventory_receipt_draft_v1(uuid)');
  if md5(v_src) is distinct from '0c479d1c5074ece56529743190a69e24' then raise exception 'receipt_stock_memory: inventory_receipt_draft_v1 is not the d479 body (md5 %)', md5(v_src) using errcode = '55000'; end if;
  v_old := '''qty'', l.value -> ''qty'',';
  v_rep := v_old || ' ''pack_size'', l.value -> ''pack_size'', ''pack_factor'', l.value -> ''pack_factor'', ''remembered'', it.id is not null and l.value ->> ''match_source'' is not distinct from ''alias'', ''auto'', it.is_active is true and l.value -> ''auto'' is not distinct from ''true''::jsonb,';
  v_new := replace(v_src, v_old, v_rep);
  if length(v_new) - length(v_src) <> length(v_rep) - length(v_old) then raise exception 'receipt_stock_memory: the qty key of the draft reader is not there exactly once' using errcode = '55000'; end if;
  execute format($e$create or replace function public.inventory_receipt_draft_v1(p_draft_id uuid)
    returns jsonb language plpgsql stable security definer set search_path = '' as %L$e$, v_new);

  -- 2d. the scan in Expenses: "Remember this name" also wakes a match that an undo had forgotten
  select replace(p.prosrc, chr(13), '') into v_src from pg_proc p where p.oid = to_regprocedure('public.s_d479_scan_post_core_v1(uuid,jsonb,jsonb,text,boolean)');
  if md5(v_src) is distinct from '632a549fcb7021765cc87a2bcf2c6d31' then raise exception 'receipt_stock_memory: s_d479_scan_post_core_v1 is not the d479 body (md5 %)', md5(v_src) using errcode = '55000'; end if;
  v_old := 'pack_factor = excluded.pack_factor, created_by = excluded.created_by;';
  v_rep := 'pack_factor = excluded.pack_factor, created_by = excluded.created_by, pack_read = null, forgotten_at = null;';
  v_new := replace(v_src, v_old, v_rep);
  if length(v_new) - length(v_src) <> length(v_rep) - length(v_old) then raise exception 'receipt_stock_memory: the alias line of the scan core is not there exactly once' using errcode = '55000'; end if;
  execute format($e$create or replace function public.s_d479_scan_post_core_v1(p_draft_id uuid, p_lines jsonb, p_payment jsonb, p_key text, p_use_today boolean)
    returns jsonb language plpgsql security definer set search_path = '' as %L$e$, v_new);

  -- 2e. undoing a scan forgets too: a wrong match would otherwise save itself again on the next receipt
  select replace(p.prosrc, chr(13), '') into v_src from pg_proc p where p.oid = to_regprocedure('public.receipt_scan_undo_v1(uuid,text)');
  if md5(v_src) is distinct from '1b8a8bf27de327bb3b3b35fbcd38ced0' then raise exception 'receipt_stock_memory: receipt_scan_undo_v1 is not the d479 body (md5 %)', md5(v_src) using errcode = '55000'; end if;
  v_old := '  update public.inventory_receipt_drafts set status = ''scan_undone'',';
  v_rep := E'  update public.receipt_item_aliases a set forgotten_at = now()\n   where a.property_id = d.property_id and a.forgotten_at is null\n     and a.alias_norm in (select public.s_d479_alias_norm_v1(l.value ->> ''description'') from jsonb_array_elements(d.lines) l);\n' || v_old;
  v_new := replace(v_src, v_old, v_rep);
  if length(v_new) - length(v_src) <> length(v_rep) - length(v_old) then raise exception 'receipt_stock_memory: the last update of the scan undo is not there exactly once' using errcode = '55000'; end if;
  execute format($e$create or replace function public.receipt_scan_undo_v1(p_draft_id uuid, p_reason text)
    returns jsonb language plpgsql security definer set search_path = '' as %L$e$, v_new);
end $g$;

-- 3. was this already added? ------------------------------------------------------------------------------------------------------------------------------------------
-- p_items: [{item_id, units, cost}] (cost = what the line cost, or null). Reads only. null = nothing like it. Never an amount in the answer: cleaners read it (D-330).
create or replace function public.s_receipt_lookalike_v1(p_d public.inventory_receipt_drafts, p_date date, p_items jsonb)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_kind text; e public.inventory_receipt_drafts%rowtype; pu public.inventory_purchases%rowtype; v_sha text := coalesce(p_d.photo_sha256, p_d.receipt_sha256); v_items jsonb; v_by uuid;
begin
  -- the same photo, or the same order or parcel number (90 days for an order number: small shops start their short numbers again)
  select x.* into e from public.inventory_receipt_drafts x
   where x.property_id = p_d.property_id and x.id <> p_d.id and x.status in ('confirmed', 'scan_posted', 'scan_waiting')
     and (coalesce(x.photo_sha256, x.receipt_sha256) = v_sha or x.receipt_path = p_d.receipt_path or (x.order_no = p_d.order_no and x.created_at > now() - interval '90 days') or x.tracking_no = p_d.tracking_no)
   order by x.created_at desc, x.id limit 1;
  if found then
    v_kind := case when coalesce(e.photo_sha256, e.receipt_sha256) = v_sha or e.receipt_path = p_d.receipt_path then 'photo' when e.order_no = p_d.order_no then 'order' else 'parcel' end;
  else
    -- the same item, price and day, unless both carry a number and the numbers differ
    select q.* into pu
      from jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) w
      join public.inventory_purchases q on q.item_id = public.try_uuid(w.value ->> 'item_id') and q.purchased_at = p_date
      left join public.inventory_receipt_drafts x on x.property_id = p_d.property_id and q.id = any (x.purchase_ids)
     where (x.id is null or x.id <> p_d.id)
       and case when w.value ->> 'cost' is not null and q.total_cost is not null then abs(q.total_cost - (w.value ->> 'cost')::numeric) <= 0.05
                else q.qty = (w.value ->> 'units')::numeric end
       and not coalesce(x.order_no <> p_d.order_no, false) and not coalesce(x.tracking_no <> p_d.tracking_no, false)
     order by q.created_at desc, q.id limit 1;
    if not found then return null; end if;
    v_kind := 'item';
    select x.* into e from public.inventory_receipt_drafts x where x.property_id = p_d.property_id and pu.id = any (x.purchase_ids) limit 1;
  end if;
  v_by := e.created_by;
  select jsonb_agg(jsonb_build_object('name', i.name, 'units', q.qty, 'unit', i.unit) order by i.name) into v_items
    from public.inventory_purchases q join public.inventory_items i on i.id = q.item_id
   where q.id = any (case when e.id is not null then coalesce(e.purchase_ids, '{}'::uuid[]) else array[pu.id] end);
  return jsonb_build_object('kind', v_kind, 'waiting', e.status is not distinct from 'scan_waiting', 'vendor', coalesce(e.vendor, pu.supplier), 'purchased_on', coalesce(e.purchased_on, pu.purchased_at),
    'added_at', coalesce(e.confirmed_at, e.created_at, pu.created_at), 'items', coalesce(v_items, '[]'::jsonb),
    'added_by', (select coalesce(nullif(btrim(u.raw_app_meta_data ->> 'display_name'), ''), nullif(btrim(u.raw_user_meta_data ->> 'display_name'), '')) from auth.users u where u.id = v_by));
end;
$$;

-- For a scan in Expenses (asked before it saves by itself, and on its check page): the matched lines as they were read.
create or replace function public.receipt_lookalike_v1(p_draft_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare d public.inventory_receipt_drafts%rowtype; v_items jsonb;
begin
  if auth.uid() is null then raise exception using errcode = '42501', message = 'authentication required'; end if;
  select * into d from public.inventory_receipt_drafts where id = p_draft_id;
  if not found or left(d.status, 5) <> 'scan_' then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if not public.current_staff_authorized('approve_payment', d.property_id) then return jsonb_build_object('ok', false, 'error', 'forbidden'); end if;
  select jsonb_agg(jsonb_build_object('item_id', l.value ->> 'match_item_id', 'cost', l.value -> 'line_total',
                                      'units', coalesce((l.value ->> 'qty')::numeric, 1) * coalesce((l.value ->> 'pack_size')::numeric, 1)))
    into v_items from jsonb_array_elements(d.lines) l where l.value ->> 'match_item_id' is not null;
  return jsonb_build_object('ok', true, 'earlier', public.s_receipt_lookalike_v1(d, coalesce(d.purchased_on, public.manila_today()), v_items));
end;
$$;

-- 4. add to stock, version 2 ------------------------------------------------------------------------------------------------------------------------------------------
-- The same writes as v1 (the shared core), after the check in 3 and followed by the memory. {ok:false, error:'already_added', earlier:{...}} writes nothing; the same call with p_add_anyway true adds it.
create or replace function public.inventory_receipt_confirm_v2(p_draft_id uuid, p_lines jsonb, p_purchased_on date default null, p_idempotency_key text default null, p_add_anyway boolean default false)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare d public.inventory_receipt_drafts%rowtype; v_today date := public.manila_today(); v_date date; v_items jsonb; v_hit jsonb; v_res jsonb; v_manage boolean;
begin
  if auth.uid() is null then raise exception using errcode = '42501', message = 'authentication required'; end if;
  select * into d from public.inventory_receipt_drafts where id = p_draft_id for update;
  if not found then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  v_manage := public.current_staff_authorized('manage_inventory', d.property_id);
  if not (public.current_staff_authorized('report_supply', d.property_id) and (d.created_by = auth.uid() or v_manage)) then return jsonb_build_object('ok', false, 'error', 'forbidden'); end if;
  if d.status <> 'draft' then return public.s_inventory_receipt_confirm_core_v1(p_draft_id, p_lines, p_purchased_on, p_idempotency_key, false); end if; -- a replay, or not_draft
  if p_purchased_on > v_today or p_purchased_on < v_today - 365 then return jsonb_build_object('ok', false, 'error', 'bad_date'); end if;
  v_date := coalesce(p_purchased_on, case when d.purchased_on between v_today - 365 and v_today then d.purchased_on end, v_today);

  if not coalesce(p_add_anyway, false) and jsonb_typeof(p_lines) = 'array' then
    perform pg_advisory_xact_lock(hashtextextended('receipt-add:' || d.property_id::text, 0)); -- two phones adding one order at the same moment
    -- a malformed line is left out here; the core refuses it
    select jsonb_agg(jsonb_build_object('item_id', p.value ->> 'item_id', 'units', p.value ->> 'qty_units',
                     'cost', case when coalesce(l.value ->> 'unit_cost', '') ~ '^[0-9]+(\.[0-9]+)?$' then coalesce((l.value ->> 'qty')::numeric, 1) * (l.value ->> 'unit_cost')::numeric end))
      into v_items
      from jsonb_array_elements(p_lines) p left join jsonb_array_elements(d.lines) l on l.value ->> 'line_no' = p.value ->> 'line_no'
     where jsonb_typeof(p.value) = 'object' and coalesce(p.value ->> 'skip', 'false') <> 'true' and p.value ->> 'item_id' is not null
       and coalesce(p.value ->> 'qty_units', '') ~ '^[0-9]{1,7}(\.[0-9]{1,2})?$';
    v_hit := public.s_receipt_lookalike_v1(d, v_date, v_items);
    if v_hit is not null then return jsonb_build_object('ok', false, 'error', 'already_added', 'earlier', v_hit); end if;
  end if;

  v_res := public.s_inventory_receipt_confirm_core_v1(p_draft_id, p_lines, v_date, p_idempotency_key, false);
  if (v_res ->> 'ok')::boolean is not true then return v_res; end if;

  -- the memory: one row per kept line, in the order the core booked them. The last person who checked the line is right.
  insert into public.receipt_item_aliases(property_id, alias_norm, item_id, pack_factor, pack_read, created_by)
  select distinct on (k.norm) d.property_id, k.norm, q.item_id, case when k.factor = trunc(k.factor) then k.factor end, k.pack_read, auth.uid() -- a part count (2 on the receipt, 1 arrived) is not a pack size: the item is remembered, the count is asked again
    from (select row_number() over (order by (p.value ->> 'line_no')::integer) as n, public.s_d479_alias_norm_v1(l.value ->> 'description') as norm,
                 round((p.value ->> 'qty_units')::numeric / coalesce(nullif((l.value ->> 'qty')::numeric, 0), 1), 4) as factor,
                 case when coalesce(l.value ->> 'pack_size', '') ~ '^[0-9]{1,6}(\.[0-9]{1,4})?$' then nullif((l.value ->> 'pack_size')::numeric, 0) end as pack_read
            from jsonb_array_elements(p_lines) p join jsonb_array_elements(d.lines) l on l.value ->> 'line_no' = p.value ->> 'line_no'
           where coalesce(p.value ->> 'skip', 'false') <> 'true') k
    join public.inventory_receipt_drafts x on x.id = d.id
    join public.inventory_purchases q on q.id = x.purchase_ids[k.n]
   where char_length(k.norm) >= 3 and k.norm <> 'item' and k.factor > 0
   order by k.norm, k.n desc
  on conflict (property_id, alias_norm) do update set item_id = excluded.item_id, pack_factor = excluded.pack_factor, pack_read = excluded.pack_read, created_by = excluded.created_by, forgotten_at = null;
  return v_res;
end;
$$;

-- 5. grants, in full ----------------------------------------------------------------------------------------------------------------------------------------------------
revoke all on function public.s_inventory_receipt_confirm_core_v1(uuid, jsonb, date, text, boolean) from public, anon, authenticated, service_role;
revoke all on function public.s_receipt_lookalike_v1(public.inventory_receipt_drafts, date, jsonb) from public, anon, authenticated, service_role;
revoke all on function public.receipt_lookalike_v1(uuid) from public, anon, authenticated, service_role;
revoke all on function public.inventory_receipt_confirm_v2(uuid, jsonb, date, text, boolean) from public, anon, authenticated, service_role;
grant execute on function public.receipt_lookalike_v1(uuid) to authenticated;
grant execute on function public.inventory_receipt_confirm_v2(uuid, jsonb, date, text, boolean) to authenticated;
comment on function public.inventory_receipt_confirm_v2(uuid, jsonb, date, text, boolean) is 'report_supply. Adds a receipt draft to stock once: already_added when it looks like an earlier entry (p_add_anyway adds it), then remembers receipt text -> item.';
