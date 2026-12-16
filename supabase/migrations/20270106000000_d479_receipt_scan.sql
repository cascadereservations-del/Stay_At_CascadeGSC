-- Release d479_receipt_scan_20270106 (D-479, lane L1). Receipt scan in Expenses: a priced read, a posting confirm, a "waiting" state for an unpaid order, a receive step, an atomic undo, and learned item names.
-- One flow, no second review path: the scan uses the existing inventory_receipt_drafts table with its own statuses; the staff supply read, confirm, cancel and undo never see or act on a scan draft.
-- COLUMNS   inventory_receipt_drafts.receipt_sha256 (check ^[0-9a-f]{64}$, index on (property_id, receipt_sha256) where status <> 'cancelled'), .paid, .payment_method (gcash, bank, cash, card, other), .card_last4 (^[0-9]{4}$),
--           .scan_decisions (the validated per-line decisions of a waiting order; private to this release, not in the L2 contract). The status check gains scan_review, scan_waiting, scan_posted, scan_undone.
-- TABLE     receipt_item_aliases (store text -> item, "Remember this name"). RLS on; service_role may read it; written only by receipt_scan_post_v1 / receipt_scan_receive_v1.
-- FUNCTIONS (client, authenticated only, approve_payment): receipt_scan_read_v1, receipt_scan_post_v1, receipt_scan_wait_v1, receipt_scan_receive_v1, receipt_scan_waiting_v1, receipt_scan_cancel_v1, receipt_scan_undo_v1.
--           (private, NO grant to any client role): s_d479_inventory_receipt_core_v1 (F2: record_inventory_receipt_v1 without its manage_inventory check; built from the live body, md5 guarded),
--           s_d479_scan_check_v1, s_d479_scan_dup_v1, s_d479_scan_post_core_v1, s_d479_alias_norm_v1.
--           (replaced) inventory_receipt_draft_v1: the one-line patch that makes a scan draft not_found for the staff reader. Nothing else of the staff supply flow changes.
--           (replaced) s_stock_expense_sync_v1: one line (4b) so a scan group (rcpt:scan:<draft>) is never "incomplete"; a 0.00 line there is a free promo pack. md5 153348d5 -> 60418b30.
-- NOT CHANGED (md5 pinned by the guard or by the suite): record_inventory_receipt_v1 (s144 body 9a56518a), the s134 trigger and the other s134 bodies, admin_save_transaction_v2, inventory_receipt_confirm / cancel / undo.
-- The post runs: stock lines (private core, key scan:<draft>:g<n>) -> SET CONSTRAINTS public.s134_stock_expense_sync IMMEDIATE (F1: the sync builds the one ledger row now, not at commit) -> payment_method, card_last4,
-- the exact stock total and the receipt hash on that row -> SET CONSTRAINTS ... DEFERRED -> expense-only lines through admin_save_transaction_v2 (F6: after the sync, so the sync never sees them as an unlinked supplies row).
-- Any refusal inside the post rolls back every write of that call (an inner block with its own savepoint) and answers {ok:false, error}.
-- No begin/commit in this file: scripts/migrations/apply-release-on-host.sh wraps it with the ledger row.
-- Guard (55000, nothing changes): the objects this release leans on exist, and record_inventory_receipt_v1 is the s144 body.
-- Rollback: supabase/rollbacks/20270106000000_d479_receipt_scan.sql (refuses once a scan draft or an alias exists).

-- 0. guard ------------------------------------------------------------------------------------------------------------------------------------------------------------
do $g$
declare v text;
begin
  select md5(replace(p.prosrc, chr(13), '')) into v from pg_proc p where p.oid = to_regprocedure('public.record_inventory_receipt_v1(uuid,numeric,numeric,text,date,text,uuid,text,uuid,text)');
  if v is null then raise exception 'd479: record_inventory_receipt_v1 is missing (apply s132 first)' using errcode = '55000'; end if;
  if v is distinct from '9a56518afa5535a60e2943846b06da0e' then
    raise exception 'd479: record_inventory_receipt_v1 is not the s144 body this release was cut from (md5 %): re-cut the private core from the live body', v using errcode = '55000';
  end if;
  if to_regclass('public.inventory_receipt_drafts') is null then raise exception 'd479: inventory_receipt_drafts is missing (apply s110 first)' using errcode = '55000'; end if;
  if to_regprocedure('public.inventory_receipt_draft_v1(uuid)') is null then raise exception 'd479: inventory_receipt_draft_v1 is missing (apply s110 first)' using errcode = '55000'; end if;
  if to_regprocedure('public.admin_save_transaction_v2(uuid,jsonb,text)') is null then raise exception 'd479: admin_save_transaction_v2 is missing (apply s143 first)' using errcode = '55000'; end if;
  if to_regprocedure('public.s_txn_void_core_v1(uuid,text,text,boolean)') is null then raise exception 'd479: s_txn_void_core_v1 is missing (apply s134 first)' using errcode = '55000'; end if;
  if to_regprocedure('public.manila_today()') is null then raise exception 'd479: public.manila_today() is missing' using errcode = '55000'; end if;
  if to_regprocedure('public.try_uuid(text)') is null then raise exception 'd479: public.try_uuid(text) is missing' using errcode = '55000'; end if;
  if to_regprocedure('public.inventory_human_authorized(uuid)') is null then raise exception 'd479: public.inventory_human_authorized(uuid) is missing' using errcode = '55000'; end if;
  if not exists (select 1 from pg_trigger t where t.tgrelid = 'public.inventory_purchases'::regclass and t.tgname = 's134_stock_expense_sync' and t.tgconstraint <> 0 and t.tgdeferrable) then
    raise exception 'd479: the deferred constraint trigger s134_stock_expense_sync is missing (apply s134 first)' using errcode = '55000';
  end if;
  if not exists (select 1 from pg_constraint c where c.conrelid = 'public.transactions'::regclass and c.conname = 'transactions_payment_method_check') then
    raise exception 'd479: transactions_payment_method_check is missing (apply s143 first)' using errcode = '55000';
  end if;
end $g$;

-- 1. draft columns and statuses (F3, F4) ------------------------------------------------------------------------------------------------------------------------------
alter table public.inventory_receipt_drafts add column if not exists receipt_sha256 text check (receipt_sha256 is null or receipt_sha256 ~ '^[0-9a-f]{64}$');
alter table public.inventory_receipt_drafts add column if not exists paid boolean;
alter table public.inventory_receipt_drafts add column if not exists payment_method text check (payment_method is null or payment_method in ('gcash', 'bank', 'cash', 'card', 'other'));
alter table public.inventory_receipt_drafts add column if not exists card_last4 text check (card_last4 is null or card_last4 ~ '^[0-9]{4}$');
alter table public.inventory_receipt_drafts add column if not exists scan_decisions jsonb check (scan_decisions is null or (jsonb_typeof(scan_decisions) = 'array' and jsonb_array_length(scan_decisions) <= 100));
comment on column public.inventory_receipt_drafts.receipt_sha256 is 'D-479: SHA-256 of the scanned file (hex). A second scan or post of the same file is refused while a non-cancelled draft or a non-void ledger row (ocr_raw.receipt_sha256) holds it.';
comment on column public.inventory_receipt_drafts.scan_decisions is 'D-479: the validated per-line decisions saved by receipt_scan_wait_v1; receipt_scan_receive_v1 posts them.';

do $c$
declare r record;
begin
  for r in select c.conname from pg_constraint c
            where c.conrelid = 'public.inventory_receipt_drafts'::regclass and c.contype = 'c'
              and pg_get_constraintdef(c.oid) like '%status%' and pg_get_constraintdef(c.oid) like '%confirmed%' loop
    execute format('alter table public.inventory_receipt_drafts drop constraint %I', r.conname);
  end loop;
  alter table public.inventory_receipt_drafts add constraint inventory_receipt_drafts_status_check
    check (status in ('draft', 'confirmed', 'cancelled', 'scan_review', 'scan_waiting', 'scan_posted', 'scan_undone'));
end $c$;

create index if not exists inventory_receipt_drafts_sha_idx on public.inventory_receipt_drafts (property_id, receipt_sha256) where status <> 'cancelled' and receipt_sha256 is not null;

-- the ocr-receipt function inserts the scan draft with the service client (the same grant s110 gave); restated in full (ML-21)
revoke all on table public.inventory_receipt_drafts from public, anon, authenticated, service_role;
grant select, insert on table public.inventory_receipt_drafts to service_role;

-- 2. learned names ----------------------------------------------------------------------------------------------------------------------------------------------------
create table if not exists public.receipt_item_aliases (
  id uuid primary key default gen_random_uuid(),
  property_id uuid not null references public.properties(id) on delete restrict,
  alias_norm text not null check (char_length(alias_norm) between 1 and 200),
  item_id uuid not null references public.inventory_items(id) on delete cascade,
  pack_factor numeric check (pack_factor is null or pack_factor > 0),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  unique (property_id, alias_norm)
);
create index if not exists receipt_item_aliases_item_idx on public.receipt_item_aliases (item_id);
alter table public.receipt_item_aliases enable row level security;
revoke all on table public.receipt_item_aliases from public, anon, authenticated, service_role;
grant select on table public.receipt_item_aliases to service_role;
comment on table public.receipt_item_aliases is 'D-479: store receipt text (lower case, every run of non a-z0-9 characters one space) -> inventory item, made by "Remember this name". pack_factor = units in one pack when the receipt counts packs. No client grant: ocr-receipt reads it with the service role; only receipt_scan_post_v1 / receipt_scan_receive_v1 write it.';

-- the one normaliser: the ocr-receipt aliasNorm() gives the same text ('  Breeze  6+1 Sachet!! ' -> 'breeze 6 1 sachet')
create or replace function public.s_d479_alias_norm_v1(p_text text)
returns text language sql immutable set search_path = '' as $$
  select btrim(regexp_replace(lower(coalesce(p_text, '')), '[^a-z0-9]+', ' ', 'g'))
$$;

-- 3. the private stock core (F2) --------------------------------------------------------------------------------------------------------------------------------------
-- record_inventory_receipt_v1 without its manage_inventory check. Built from the LIVE body (md5 9a56518a, s91 + s120 + s132 + s144) by removing that one line, so the two cannot drift:
-- a later change to record_inventory_receipt_v1 makes the guard stop this file until the core is re-cut. No grant to any client role: only the scan post and the scan undo call it, after admin_require('approve_payment').
do $g$
declare v_src text; v_new text;
begin
  select replace(p.prosrc, chr(13), '') into v_src from pg_proc p where p.oid = to_regprocedure('public.record_inventory_receipt_v1(uuid,numeric,numeric,text,date,text,uuid,text,uuid,text)');
  if md5(v_src) is distinct from '9a56518afa5535a60e2943846b06da0e' then raise exception 'd479: record_inventory_receipt_v1 is not the s144 body (md5 %)', md5(v_src) using errcode = '55000'; end if;
  v_new := replace(v_src, E'  perform public.admin_require(''manage_inventory'', i.property_id);\n', '');
  if v_new = v_src or md5(v_new) is distinct from '729584d60a34e20b37d9aded198549fa' then
    raise exception 'd479: the private receipt core did not come out as expected (md5 %)', md5(v_new) using errcode = '55000';
  end if;
  execute format($e$create or replace function public.s_d479_inventory_receipt_core_v1(p_item_id uuid, p_packs numeric, p_unit_cost numeric, p_supplier text, p_purchased_at date, p_receipt_path text, p_shopping_list_id uuid, p_idempotency_key text, p_supplier_id uuid default null, p_note text default null)
    returns jsonb language plpgsql security definer set search_path = '' as %L$e$, v_new);
end $g$;

-- 4. the staff supply reader never shows a scan draft (ML-11) ---------------------------------------------------------------------------------------------------------
-- inventory_receipt_draft_v1 had no status filter. The staff confirm, cancel and undo already refuse any status but draft / confirmed (not_draft, not_confirmed).
do $g$
declare v_src text; v_new text; v_anchor text := E'  select * into d from public.inventory_receipt_drafts where id = p_draft_id;\n  if not found then return jsonb_build_object(''ok'', false, ''error'', ''not_found''); end if;';
begin
  select replace(p.prosrc, chr(13), '') into v_src from pg_proc p where p.oid = to_regprocedure('public.inventory_receipt_draft_v1(uuid)');
  if position('left(d.status, 5) = ''scan_''' in v_src) > 0 then raise notice 'd479: inventory_receipt_draft_v1 already hides scan drafts'; return; end if;
  if (length(v_src) - length(replace(v_src, v_anchor, ''))) <> length(v_anchor) then raise exception 'd479: the inventory_receipt_draft_v1 patch point is not there exactly once' using errcode = '55000'; end if;
  v_new := replace(v_src, v_anchor, E'  select * into d from public.inventory_receipt_drafts where id = p_draft_id;\n  if not found or left(d.status, 5) = ''scan_'' then return jsonb_build_object(''ok'', false, ''error'', ''not_found''); end if;');
  execute format($e$create or replace function public.inventory_receipt_draft_v1(p_draft_id uuid)
    returns jsonb language plpgsql stable security definer set search_path = '' as %L$e$, v_new);
end $g$;
revoke all on function public.inventory_receipt_draft_v1(uuid) from public, anon, authenticated, service_role;
grant execute on function public.inventory_receipt_draft_v1(uuid) to authenticated;

-- 4b. the s134 sync keeps a scanned receipt complete (Lloyd 2026-12-16: "fix it the promo edit gap") ----------------------------------------------------------------
-- In a scan group (rcpt:scan:<draft>) finance priced every line on review, so a 0.00 line is a free promo pack, not a missing price. Without this, any later edit of a purchase in the
-- group re-ran the sync, which counted the 0.00 line as unpriced and sent the row back to pending_review with s134_incomplete. One line of the live s134 body changes; md5-guarded both ways.
do $g$
declare v_src text; v_new text;
  v_old text := E'v_incomplete := v_amt > 0 and v_priced < v_n and v_total is null;';
  v_rep text := E'v_incomplete := v_amt > 0 and v_priced < v_n and v_total is null\n                    and not (p_group like ''rcpt:scan:%'' and exists (select 1 from public.inventory_receipt_drafts sd where sd.id = public.try_uuid(substr(p_group, 11)) and left(sd.status, 5) = ''scan_''));';
begin
  select replace(p.prosrc, chr(13), '') into v_src from pg_proc p where p.oid = to_regprocedure('public.s_stock_expense_sync_v1(text)');
  if md5(v_src) = '60418b30b928a45b74c9ca5e5691e3ef' then raise notice 'd479: s_stock_expense_sync_v1 already keeps scan groups complete'; return; end if;
  if md5(v_src) is distinct from '153348d5516ecdf9f6783db258d24fc6' then raise exception 'd479: s_stock_expense_sync_v1 is not the s134 body (md5 %)', md5(v_src) using errcode = '55000'; end if;
  v_new := replace(v_src, v_old, v_rep);
  if md5(v_new) is distinct from '60418b30b928a45b74c9ca5e5691e3ef' then raise exception 'd479: the s_stock_expense_sync_v1 patch did not come out as expected (md5 %)', md5(v_new) using errcode = '55000'; end if;
  execute format($e$create or replace function public.s_stock_expense_sync_v1(p_group text)
    returns void language plpgsql security definer set search_path = '' as %L$e$, v_new);
end $g$;
revoke all on function public.s_stock_expense_sync_v1(text) from public, anon, authenticated, service_role;

-- 5. validation of the person's decisions (one entry per draft line) ---------------------------------------------------------------------------------------------------
-- Answers {ok:true, lines:[normalised], method, card_last4, auto} or {ok:false, error, line_no?}. Reads only; the caller decides when to write. Unknown is refused, never defaulted (ML-05, ML-64).
create or replace function public.s_d479_scan_check_v1(p_d public.inventory_receipt_drafts, p_lines jsonb, p_payment jsonb, p_need_method boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  e jsonb; v_no integer; v_seen integer[] := '{}'; v_want integer[]; v_kind text; v_out jsonb := '[]'::jsonb; v_ni jsonb; v_item uuid; it public.inventory_items%rowtype;
  v_packs numeric; v_size numeric; v_tot numeric; v_cat uuid; v_slug text; v_nonhome integer := 0; v_meth text; v_l4 text; v_auto boolean := false; v_rem boolean;
  c_uuid constant text := '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
begin
  select coalesce(array_agg(x.n order by x.n), '{}') into v_want
    from (select (l.value ->> 'line_no')::integer n from jsonb_array_elements(p_d.lines) l where coalesce(l.value ->> 'line_no', '') ~ '^[0-9]{1,6}$') x;
  if p_lines is null or jsonb_typeof(p_lines) <> 'array' or cardinality(v_want) = 0 or jsonb_array_length(p_lines) <> cardinality(v_want) then
    return jsonb_build_object('ok', false, 'error', 'bad_lines', 'line_no', null);
  end if;
  for e in select value from jsonb_array_elements(p_lines) loop
    if jsonb_typeof(e) <> 'object' or coalesce(e ->> 'line_no', '') !~ '^[0-9]{1,6}$' then return jsonb_build_object('ok', false, 'error', 'bad_lines', 'line_no', null); end if;
    v_no := (e ->> 'line_no')::integer;
    if v_no = any (v_seen) or not (v_no = any (v_want)) then return jsonb_build_object('ok', false, 'error', 'bad_lines', 'line_no', v_no); end if;
    v_seen := v_seen || v_no;
    v_kind := e ->> 'kind';
    if jsonb_typeof(e -> 'kind') is distinct from 'string' or v_kind not in ('stock', 'new', 'expense', 'home') then return jsonb_build_object('ok', false, 'error', 'bad_lines', 'line_no', v_no); end if;
    v_rem := false;
    if jsonb_typeof(e -> 'remember') = 'boolean' then v_rem := (e ->> 'remember')::boolean;
    elsif e -> 'remember' is not null and jsonb_typeof(e -> 'remember') <> 'null' then return jsonb_build_object('ok', false, 'error', 'bad_lines', 'line_no', v_no); end if;
    v_item := null; v_ni := null; v_packs := null; v_size := null; v_tot := null; v_cat := null; v_slug := null;
    if v_kind <> 'home' then
      v_nonhome := v_nonhome + 1;
      if jsonb_typeof(e -> 'line_total') is distinct from 'number' or (e ->> 'line_total') !~ '^[0-9]{1,8}(\.[0-9]{1,2})?$' then return jsonb_build_object('ok', false, 'error', 'bad_lines', 'line_no', v_no); end if;
      v_tot := (e ->> 'line_total')::numeric;
    end if;
    if v_kind in ('stock', 'new') then
      if jsonb_typeof(e -> 'packs') is distinct from 'number' or (e ->> 'packs') !~ '^[0-9]{1,6}(\.[0-9]{1,4})?$'
         or jsonb_typeof(e -> 'pack_size') is distinct from 'number' or (e ->> 'pack_size') !~ '^[0-9]{1,6}(\.[0-9]{1,4})?$' then
        return jsonb_build_object('ok', false, 'error', 'bad_lines', 'line_no', v_no);
      end if;
      v_packs := (e ->> 'packs')::numeric; v_size := (e ->> 'pack_size')::numeric;
      if v_packs <= 0 or v_size <= 0 or round(v_packs * v_size, 2) <= 0 or round(v_packs * v_size, 2) >= 10000000 then return jsonb_build_object('ok', false, 'error', 'bad_lines', 'line_no', v_no); end if;
      if v_kind = 'stock' then
        if jsonb_typeof(e -> 'item_id') is distinct from 'string' or (e ->> 'item_id') !~ c_uuid then return jsonb_build_object('ok', false, 'error', 'bad_lines', 'line_no', v_no); end if;
        v_item := (e ->> 'item_id')::uuid;
        select * into it from public.inventory_items x where x.id = v_item and x.property_id = p_d.property_id and coalesce(x.is_active, false);
        if not found then return jsonb_build_object('ok', false, 'error', 'bad_lines', 'line_no', v_no); end if;
        -- a movement-controlled item books through the movement ledger, which only an owner or admin may write (none in production at s99f); finance gets a plain refusal, never a half post
        if it.movement_controlled_at is not null and not public.inventory_human_authorized(p_d.property_id) then
          return jsonb_build_object('ok', false, 'error', 'bad_lines', 'line_no', v_no, 'reason', 'controlled_item');
        end if;
      else
        v_ni := e -> 'new_item';
        if jsonb_typeof(v_ni) is distinct from 'object'
           or char_length(btrim(coalesce(v_ni ->> 'name', ''))) not between 2 and 80
           or char_length(btrim(coalesce(v_ni ->> 'category', ''))) not between 1 and 60
           or char_length(btrim(coalesce(nullif(v_ni ->> 'unit', ''), 'pc'))) not between 1 and 20 then
          return jsonb_build_object('ok', false, 'error', 'bad_lines', 'line_no', v_no);
        end if;
        v_ni := jsonb_build_object('name', btrim(v_ni ->> 'name'), 'category', btrim(v_ni ->> 'category'), 'unit', btrim(coalesce(nullif(v_ni ->> 'unit', ''), 'pc')));
      end if;
    elsif v_kind = 'expense' then
      if v_tot <= 0 or jsonb_typeof(e -> 'category_id') is distinct from 'string' or (e ->> 'category_id') !~ c_uuid then return jsonb_build_object('ok', false, 'error', 'bad_lines', 'line_no', v_no); end if;
      v_cat := (e ->> 'category_id')::uuid;
      select c.slug into v_slug from public.expense_categories c
       where c.id = v_cat and c.property_id = p_d.property_id and c.is_active and c.slug not in ('guest_refund', 'airbnb_adjustment');
      if not found then return jsonb_build_object('ok', false, 'error', 'bad_lines', 'line_no', v_no); end if;
    end if;
    v_out := v_out || jsonb_build_array(jsonb_build_object('line_no', v_no, 'kind', v_kind, 'item_id', v_item, 'new_item', v_ni, 'packs', v_packs, 'pack_size', v_size,
                                         'line_total', v_tot, 'category_id', v_cat, 'category_slug', v_slug, 'remember', v_rem));
  end loop;
  if v_nonhome = 0 then return jsonb_build_object('ok', false, 'error', 'bad_lines', 'line_no', null, 'reason', 'nothing_to_post'); end if;

  if p_payment is not null and jsonb_typeof(p_payment) <> 'object' then return jsonb_build_object('ok', false, 'error', 'bad_method'); end if;
  v_meth := nullif(lower(btrim(coalesce(p_payment ->> 'method', ''))), '');
  if v_meth is null then
    if p_need_method then return jsonb_build_object('ok', false, 'error', 'bad_method'); end if;
  elsif v_meth not in ('gcash', 'bank', 'cash', 'card', 'other') then
    return jsonb_build_object('ok', false, 'error', 'bad_method');
  end if;
  v_l4 := nullif(btrim(coalesce(p_payment ->> 'card_last4', '')), '');
  if v_l4 is not null and v_l4 !~ '^[0-9]{4}$' then return jsonb_build_object('ok', false, 'error', 'bad_method'); end if;
  if jsonb_typeof(p_payment -> 'auto') not in ('boolean', 'null') then return jsonb_build_object('ok', false, 'error', 'bad_method'); end if;
  v_auto := coalesce((p_payment ->> 'auto')::boolean, false);
  return jsonb_build_object('ok', true, 'lines', v_out, 'method', v_meth, 'card_last4', v_l4, 'auto', v_auto);
end;
$$;

-- the same file twice (F3): another scan that is waiting or posted, or a non-void ledger row, holds the hash (a review draft that was never kept, a cancelled or an undone one holds nothing). Serialised on the hash so two posts cannot both pass.
create or replace function public.s_d479_scan_dup_v1(p_d public.inventory_receipt_drafts)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_id uuid;
begin
  if p_d.receipt_sha256 is null then return null; end if;
  perform pg_advisory_xact_lock(hashtextextended('d479:scan-sha:' || p_d.receipt_sha256, 0));
  select x.id into v_id from public.inventory_receipt_drafts x
   where x.property_id = p_d.property_id and x.receipt_sha256 = p_d.receipt_sha256 and x.id <> p_d.id and x.status in ('scan_waiting', 'scan_posted') order by x.created_at, x.id limit 1;
  if v_id is not null then return jsonb_build_object('ok', false, 'error', 'duplicate_receipt', 'draft_id', v_id); end if;
  select t.id into v_id from public.transactions t
   where t.property_id = p_d.property_id and t.status <> 'void' and t.ocr_raw ->> 'receipt_sha256' = p_d.receipt_sha256 order by t.created_at, t.id limit 1;
  if v_id is not null then return jsonb_build_object('ok', false, 'error', 'duplicate_receipt', 'transaction_id', v_id); end if;
  return null;
end;
$$;

-- 6. the post (shared by post and receive) ----------------------------------------------------------------------------------------------------------------------------
-- The caller has locked the draft, checked approve_payment, the status and the replay. This validates, then writes inside an inner block: a refusal rolls every write of the call back.
create or replace function public.s_d479_scan_post_core_v1(p_draft_id uuid, p_lines jsonb, p_payment jsonb, p_key text, p_use_today boolean)
returns jsonb language plpgsql security definer set search_path = '' as $$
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
$$;

-- 7. client RPCs --------------------------------------------------------------------------------------------------------------------------------------------------------
create or replace function public.receipt_scan_read_v1(p_draft_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare d public.inventory_receipt_drafts%rowtype; v_lines jsonb; v_cats jsonb;
begin
  if auth.uid() is null then raise exception using errcode = '42501', message = 'authentication required'; end if;
  select * into d from public.inventory_receipt_drafts where id = p_draft_id;
  if not found or left(d.status, 5) <> 'scan_' then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if not public.current_staff_authorized('approve_payment', d.property_id) then return jsonb_build_object('ok', false, 'error', 'forbidden'); end if;
  select coalesce(jsonb_agg(l.value || jsonb_build_object(
           'item', case when it.id is null then null else jsonb_build_object('id', it.id, 'name', it.name, 'unit', it.unit, 'units_per_purchase', it.units_per_purchase, 'purchase_unit', it.purchase_unit, 'last_unit_cost', it.unit_cost) end,
           'suggest_item', case when si.id is null then null else jsonb_build_object('id', si.id, 'name', si.name) end) order by l.ord), '[]'::jsonb)
    into v_lines
    from jsonb_array_elements(d.lines) with ordinality l(value, ord)
    left join public.inventory_items it on it.id = public.try_uuid(l.value ->> 'match_item_id') and it.property_id = d.property_id
    left join public.inventory_items si on si.id = public.try_uuid(l.value ->> 'suggest_item_id') and si.property_id = d.property_id
   where jsonb_typeof(l.value) = 'object';
  select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'name', c.label) order by c.sort_order, c.label), '[]'::jsonb) into v_cats
    from public.expense_categories c where c.property_id = d.property_id and c.is_active and c.slug not in ('guest_refund', 'airbnb_adjustment');
  return jsonb_build_object('ok', true,
    'draft', jsonb_build_object('id', d.id, 'status', d.status, 'vendor', d.vendor, 'purchased_on', d.purchased_on, 'total', d.total, 'paid', d.paid, 'payment_method', d.payment_method,
                                'card_last4', d.card_last4, 'receipt_path', d.receipt_path, 'transaction_id', d.transaction_id, 'created_at', d.created_at),
    'lines', v_lines, 'categories', v_cats, 'decisions', d.scan_decisions);
end;
$$;

create or replace function public.receipt_scan_post_v1(p_draft_id uuid, p_lines jsonb, p_payment jsonb, p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare d public.inventory_receipt_drafts%rowtype;
begin
  if auth.uid() is null then raise exception using errcode = '42501', message = 'authentication required'; end if;
  if p_idempotency_key is null or char_length(p_idempotency_key) not between 16 and 160 then raise exception using errcode = '22023', message = 'idempotency key must be 16 to 160 characters'; end if;
  select * into d from public.inventory_receipt_drafts where id = p_draft_id for update;
  if not found or left(d.status, 5) <> 'scan_' then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if not public.current_staff_authorized('approve_payment', d.property_id) then return jsonb_build_object('ok', false, 'error', 'forbidden'); end if;
  if d.status = 'scan_posted' and d.confirm_key = p_idempotency_key then return d.confirm_result || jsonb_build_object('replay', true); end if;
  if d.status <> 'scan_review' then return jsonb_build_object('ok', false, 'error', 'bad_status'); end if;
  return public.s_d479_scan_post_core_v1(d.id, p_lines, p_payment, p_idempotency_key, false);
end;
$$;

create or replace function public.receipt_scan_wait_v1(p_draft_id uuid, p_lines jsonb, p_payment jsonb, p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare d public.inventory_receipt_drafts%rowtype; v_chk jsonb; v_dup jsonb;
begin
  if auth.uid() is null then raise exception using errcode = '42501', message = 'authentication required'; end if;
  if p_idempotency_key is null or char_length(p_idempotency_key) not between 16 and 160 then raise exception using errcode = '22023', message = 'idempotency key must be 16 to 160 characters'; end if;
  select * into d from public.inventory_receipt_drafts where id = p_draft_id for update;
  if not found or left(d.status, 5) <> 'scan_' then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if not public.current_staff_authorized('approve_payment', d.property_id) then return jsonb_build_object('ok', false, 'error', 'forbidden'); end if;
  if d.status = 'scan_waiting' and d.confirm_key = p_idempotency_key then return jsonb_build_object('ok', true, 'status', 'scan_waiting', 'replay', true); end if;
  if d.status not in ('scan_review', 'scan_waiting') then return jsonb_build_object('ok', false, 'error', 'bad_status'); end if;
  v_chk := public.s_d479_scan_check_v1(d, p_lines, p_payment, false);
  if (v_chk ->> 'ok')::boolean is not true then return v_chk; end if;
  v_dup := public.s_d479_scan_dup_v1(d);
  if v_dup is not null then return v_dup; end if;
  update public.inventory_receipt_drafts set status = 'scan_waiting', paid = false, scan_decisions = v_chk -> 'lines', payment_method = v_chk ->> 'method', card_last4 = v_chk ->> 'card_last4', confirm_key = p_idempotency_key
   where id = d.id;
  -- retention (ML-06): an abandoned scan nobody posted goes after 30 days (its photo stays in storage)
  delete from public.inventory_receipt_drafts x where x.status in ('scan_review', 'cancelled') and x.created_at < now() - interval '30 days';
  return jsonb_build_object('ok', true, 'status', 'scan_waiting', 'replay', false);
end;
$$;

create or replace function public.receipt_scan_receive_v1(p_draft_id uuid, p_payment jsonb, p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare d public.inventory_receipt_drafts%rowtype;
begin
  if auth.uid() is null then raise exception using errcode = '42501', message = 'authentication required'; end if;
  if p_idempotency_key is null or char_length(p_idempotency_key) not between 16 and 160 then raise exception using errcode = '22023', message = 'idempotency key must be 16 to 160 characters'; end if;
  select * into d from public.inventory_receipt_drafts where id = p_draft_id for update;
  if not found or left(d.status, 5) <> 'scan_' then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if not public.current_staff_authorized('approve_payment', d.property_id) then return jsonb_build_object('ok', false, 'error', 'forbidden'); end if;
  if d.status = 'scan_posted' and d.confirm_key = p_idempotency_key then return d.confirm_result || jsonb_build_object('replay', true); end if;
  if d.status <> 'scan_waiting' then return jsonb_build_object('ok', false, 'error', 'bad_status'); end if;
  if d.scan_decisions is null then return jsonb_build_object('ok', false, 'error', 'bad_lines', 'line_no', null); end if;
  -- received today: the stock and the money land on the day the goods arrive
  return public.s_d479_scan_post_core_v1(d.id, d.scan_decisions, p_payment, p_idempotency_key, true);
end;
$$;

create or replace function public.receipt_scan_waiting_v1(p_property_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception using errcode = '42501', message = 'authentication required'; end if;
  if not public.current_staff_authorized('approve_payment', p_property_id) then return jsonb_build_object('ok', false, 'error', 'forbidden'); end if;
  return jsonb_build_object('ok', true, 'rows', coalesce((
    select jsonb_agg(jsonb_build_object('id', x.id, 'vendor', x.vendor, 'purchased_on', x.purchased_on, 'total', x.total, 'line_count', jsonb_array_length(x.lines), 'created_at', x.created_at) order by x.created_at desc, x.id)
      from (select * from public.inventory_receipt_drafts d where d.property_id = p_property_id and d.status = 'scan_waiting' order by d.created_at desc, d.id limit 50) x), '[]'::jsonb));
end;
$$;

create or replace function public.receipt_scan_cancel_v1(p_draft_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare d public.inventory_receipt_drafts%rowtype;
begin
  if auth.uid() is null then raise exception using errcode = '42501', message = 'authentication required'; end if;
  select * into d from public.inventory_receipt_drafts where id = p_draft_id for update;
  if not found or (left(d.status, 5) <> 'scan_' and d.status <> 'cancelled') then return jsonb_build_object('ok', false, 'error', 'not_found'); end if;
  if not public.current_staff_authorized('approve_payment', d.property_id) then return jsonb_build_object('ok', false, 'error', 'forbidden'); end if;
  if d.status = 'cancelled' then return jsonb_build_object('ok', true, 'status', 'cancelled'); end if;
  if d.status not in ('scan_review', 'scan_waiting') then return jsonb_build_object('ok', false, 'error', 'bad_status'); end if;
  update public.inventory_receipt_drafts set status = 'cancelled' where id = d.id;
  delete from public.inventory_receipt_drafts x where x.status in ('scan_review', 'cancelled') and x.created_at < now() - interval '30 days';
  return jsonb_build_object('ok', true, 'status', 'cancelled');
end;
$$;

-- one atomic undo (F4, F9): stock back, unit cost back, the stock row and the expense rows voided. Terminal: admin_save_transaction_v2 replays a void row for the same key, so a draft is never re-posted.
create or replace function public.receipt_scan_undo_v1(p_draft_id uuid, p_reason text)
returns jsonb language plpgsql security definer set search_path = '' as $$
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
$$;

-- 8. grants restated in full (ML-21) ----------------------------------------------------------------------------------------------------------------------------------
revoke all on function public.s_d479_alias_norm_v1(text) from public, anon, authenticated, service_role;
revoke all on function public.s_d479_inventory_receipt_core_v1(uuid, numeric, numeric, text, date, text, uuid, text, uuid, text) from public, anon, authenticated, service_role;
revoke all on function public.s_d479_scan_check_v1(public.inventory_receipt_drafts, jsonb, jsonb, boolean) from public, anon, authenticated, service_role;
revoke all on function public.s_d479_scan_dup_v1(public.inventory_receipt_drafts) from public, anon, authenticated, service_role;
revoke all on function public.s_d479_scan_post_core_v1(uuid, jsonb, jsonb, text, boolean) from public, anon, authenticated, service_role;
revoke all on function public.receipt_scan_read_v1(uuid) from public, anon, authenticated, service_role;
revoke all on function public.receipt_scan_post_v1(uuid, jsonb, jsonb, text) from public, anon, authenticated, service_role;
revoke all on function public.receipt_scan_wait_v1(uuid, jsonb, jsonb, text) from public, anon, authenticated, service_role;
revoke all on function public.receipt_scan_receive_v1(uuid, jsonb, text) from public, anon, authenticated, service_role;
revoke all on function public.receipt_scan_waiting_v1(uuid) from public, anon, authenticated, service_role;
revoke all on function public.receipt_scan_cancel_v1(uuid) from public, anon, authenticated, service_role;
revoke all on function public.receipt_scan_undo_v1(uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.receipt_scan_read_v1(uuid) to authenticated;
grant execute on function public.receipt_scan_post_v1(uuid, jsonb, jsonb, text) to authenticated;
grant execute on function public.receipt_scan_wait_v1(uuid, jsonb, jsonb, text) to authenticated;
grant execute on function public.receipt_scan_receive_v1(uuid, jsonb, text) to authenticated;
grant execute on function public.receipt_scan_waiting_v1(uuid) to authenticated;
grant execute on function public.receipt_scan_cancel_v1(uuid) to authenticated;
grant execute on function public.receipt_scan_undo_v1(uuid, text) to authenticated;

comment on function public.receipt_scan_post_v1(uuid, jsonb, jsonb, text) is 'D-479: approve_payment. Posts the person''s decisions for a scanned receipt: stock lines through the private core (F2), one ledger row for the stock with the payment method (F1), expense-only lines as their own rows (F6). Same key again = the stored answer with replay true.';
comment on function public.receipt_scan_undo_v1(uuid, text) is 'D-479: approve_payment. Atomic and terminal: stock and unit cost back, the stock row and the expense rows voided; the draft becomes scan_undone and is never posted again.';
comment on function public.s_d479_inventory_receipt_core_v1(uuid, numeric, numeric, text, date, text, uuid, text, uuid, text) is 'D-479 (F2): record_inventory_receipt_v1 without the manage_inventory check, cut from the live body. Private: no client grant; only receipt_scan_post_v1 / receipt_scan_receive_v1 call it, after approve_payment.';
