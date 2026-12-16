-- Rollback of release d479_receipt_scan_20270106. Restores exactly what the forward migration changed: the scan RPCs and private helpers, the receipt_item_aliases table,
-- the draft columns, index and status check, and the inventory_receipt_draft_v1 not_found filter. Nothing wider (ML-77).
-- Refuses (55000, nothing changes) once a scan draft or an alias row exists: dropping them would destroy data and strand posted ledger rows. Undo or cancel them first, or keep the release.
-- record_inventory_receipt_v1 and admin_save_transaction_v2 were never changed, so they are not touched. The s134 sync gets its s134 body back (one line).
-- run-sql-on-host.sh does NOT wrap a file: this script carries its own begin/commit.

begin;

do $g$
begin
  if exists (select 1 from public.inventory_receipt_drafts d where d.status like 'scan\_%' escape '\') then
    raise exception 'd479 rollback: scan drafts exist; cancel or undo them and delete the rows first' using errcode = '55000';
  end if;
  if to_regclass('public.receipt_item_aliases') is not null and exists (select 1 from public.receipt_item_aliases) then
    raise exception 'd479 rollback: receipt_item_aliases has rows; export and delete them first' using errcode = '55000';
  end if;
  if exists (select 1 from public.inventory_receipt_drafts d where d.receipt_sha256 is not null or d.paid is not null or d.payment_method is not null or d.card_last4 is not null or d.scan_decisions is not null) then
    raise exception 'd479 rollback: draft rows hold scan columns; clear them first' using errcode = '55000';
  end if;
end $g$;

-- the staff reader: remove the scan filter
do $g$
declare v_src text; v_new text;
begin
  select replace(p.prosrc, chr(13), '') into v_src from pg_proc p where p.oid = to_regprocedure('public.inventory_receipt_draft_v1(uuid)');
  if v_src is null then raise exception 'd479 rollback: inventory_receipt_draft_v1 is missing' using errcode = '55000'; end if;
  if position('left(d.status, 5) = ''scan_''' in v_src) = 0 then raise notice 'd479 rollback: inventory_receipt_draft_v1 already has no scan filter'; return; end if;
  v_new := replace(v_src, 'if not found or left(d.status, 5) = ''scan_'' then return', 'if not found then return');
  if v_new = v_src or position('left(d.status, 5)' in v_new) > 0 then raise exception 'd479 rollback: the inventory_receipt_draft_v1 patch did not apply' using errcode = '55000'; end if;
  execute format($e$create or replace function public.inventory_receipt_draft_v1(p_draft_id uuid)
    returns jsonb language plpgsql stable security definer set search_path = '' as %L$e$, v_new);
end $g$;
revoke all on function public.inventory_receipt_draft_v1(uuid) from public, anon, authenticated, service_role;
grant execute on function public.inventory_receipt_draft_v1(uuid) to authenticated;

-- the s134 sync: back to the s134 body (md5-guarded)
do $g$
declare v_src text; v_new text;
  v_old text := E'v_incomplete := v_amt > 0 and v_priced < v_n and v_total is null;';
  v_rep text := E'v_incomplete := v_amt > 0 and v_priced < v_n and v_total is null\n                    and not (p_group like ''rcpt:scan:%'' and exists (select 1 from public.inventory_receipt_drafts sd where sd.id = public.try_uuid(substr(p_group, 11)) and left(sd.status, 5) = ''scan_''));';
begin
  select replace(p.prosrc, chr(13), '') into v_src from pg_proc p where p.oid = to_regprocedure('public.s_stock_expense_sync_v1(text)');
  if md5(v_src) = '153348d5516ecdf9f6783db258d24fc6' then raise notice 'd479 rollback: s_stock_expense_sync_v1 is already the s134 body'; return; end if;
  if md5(v_src) is distinct from '60418b30b928a45b74c9ca5e5691e3ef' then raise exception 'd479 rollback: s_stock_expense_sync_v1 is not the d479 body (md5 %)', md5(v_src) using errcode = '55000'; end if;
  v_new := replace(v_src, v_rep, v_old);
  if md5(v_new) is distinct from '153348d5516ecdf9f6783db258d24fc6' then raise exception 'd479 rollback: the s_stock_expense_sync_v1 restore did not come out as expected' using errcode = '55000'; end if;
  execute format($e$create or replace function public.s_stock_expense_sync_v1(p_group text)
    returns void language plpgsql security definer set search_path = '' as %L$e$, v_new);
end $g$;
revoke all on function public.s_stock_expense_sync_v1(text) from public, anon, authenticated, service_role;

drop function if exists public.receipt_scan_read_v1(uuid);
drop function if exists public.receipt_scan_post_v1(uuid, jsonb, jsonb, text);
drop function if exists public.receipt_scan_wait_v1(uuid, jsonb, jsonb, text);
drop function if exists public.receipt_scan_receive_v1(uuid, jsonb, text);
drop function if exists public.receipt_scan_waiting_v1(uuid);
drop function if exists public.receipt_scan_cancel_v1(uuid);
drop function if exists public.receipt_scan_undo_v1(uuid, text);
drop function if exists public.s_d479_scan_post_core_v1(uuid, jsonb, jsonb, text, boolean);
drop function if exists public.s_d479_scan_dup_v1(public.inventory_receipt_drafts);
drop function if exists public.s_d479_scan_check_v1(public.inventory_receipt_drafts, jsonb, jsonb, boolean);
drop function if exists public.s_d479_inventory_receipt_core_v1(uuid, numeric, numeric, text, date, text, uuid, text, uuid, text);
drop function if exists public.s_d479_alias_norm_v1(text);
drop table if exists public.receipt_item_aliases;

drop index if exists public.inventory_receipt_drafts_sha_idx;
alter table public.inventory_receipt_drafts drop constraint if exists inventory_receipt_drafts_status_check;
alter table public.inventory_receipt_drafts add constraint inventory_receipt_drafts_status_check check (status in ('draft', 'confirmed', 'cancelled'));
alter table public.inventory_receipt_drafts drop column if exists receipt_sha256;
alter table public.inventory_receipt_drafts drop column if exists paid;
alter table public.inventory_receipt_drafts drop column if exists payment_method;
alter table public.inventory_receipt_drafts drop column if exists card_last4;
alter table public.inventory_receipt_drafts drop column if exists scan_decisions;

-- grants on the table are as s110 left them (service_role select + insert); restated (ML-21)
revoke all on table public.inventory_receipt_drafts from public, anon, authenticated, service_role;
grant select, insert on table public.inventory_receipt_drafts to service_role;

commit;
