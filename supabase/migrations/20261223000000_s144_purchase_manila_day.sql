-- Release s144_purchase_manila_day_20261223. A purchase recorded without a date takes the Manila day. Expand only: two function bodies, one expression each; no table, row or ACL change.
-- record_inventory_receipt_v1 (admin receipt) and apply_inventory_purchase (Telegram OCR restock) passed coalesce(p_purchased_at, current_date). The database runs on UTC, so from 00:00 to 08:00 Manila
-- that is the previous day, and on the 1st the previous month, which hides the row from the month-scoped Expenses screen and KPI. s136 moved only the column default; this moves the two explicit fallbacks.
-- The other receive path, s_inventory_receipt_apply_v1, is unchanged: its one caller (s_inventory_receipt_confirm_core_v1) already falls back to the Manila day. Rows already stored are not touched.
-- Both bodies are patched from the live body: md5 d190f6b6 -> 9a56518a (admin receipt, s132 body) and d8b04844 -> ddbc3068 (OCR restock, s120 body).
-- No begin/commit in this file: scripts/migrations/apply-release-on-host.sh wraps it with the ledger row.
-- Guard (55000, nothing changes): each live body is the one named above or this release's. Grants restated (same signatures).
-- Rollback: supabase/rollbacks/20261223_s144_purchase_manila_day.sql.

-- 0. guard: both bodies are checked before either changes
do $g$
declare v text;
begin
  select md5(replace(p.prosrc, chr(13), '')) into v from pg_proc p where p.oid = to_regprocedure('public.record_inventory_receipt_v1(uuid,numeric,numeric,text,date,text,uuid,text,uuid,text)');
  if v is null then raise exception 's144: record_inventory_receipt_v1 is missing (apply s132 first)' using errcode = '55000'; end if;
  if v is distinct from 'd190f6b6051be034e9e9babb99cbbf56' and v is distinct from '9a56518afa5535a60e2943846b06da0e' then
    raise exception 's144: record_inventory_receipt_v1 is not the body this release was cut from (md5 %): re-cut it from the live body', v using errcode = '55000';
  end if;
  select md5(replace(p.prosrc, chr(13), '')) into v from pg_proc p where p.oid = to_regprocedure('public.apply_inventory_purchase(uuid,numeric,numeric,text,date,uuid,uuid)');
  if v is null then raise exception 's144: apply_inventory_purchase is missing (apply s120 first)' using errcode = '55000'; end if;
  if v is distinct from 'd8b04844b3f9c654c6355a1958694402' and v is distinct from 'ddbc3068bc74617c9a3b06dcacf0a4c2' then
    raise exception 's144: apply_inventory_purchase is not the body this release was cut from (md5 %): re-cut it from the live body', v using errcode = '55000';
  end if;
  if to_regprocedure('public.manila_today()') is null then raise exception 's144: public.manila_today() is missing' using errcode = '55000'; end if;
end $g$;

-- 1. admin receipt
do $g$
declare v_src text; v_new text;
begin
  select replace(p.prosrc, chr(13), '') into v_src from pg_proc p where p.oid = to_regprocedure('public.record_inventory_receipt_v1(uuid,numeric,numeric,text,date,text,uuid,text,uuid,text)');
  if md5(v_src) = '9a56518afa5535a60e2943846b06da0e' then raise notice 's144: record_inventory_receipt_v1 already carries this change'; return; end if;
  v_new := replace(v_src, $f$coalesce(p_purchased_at, current_date)$f$, $r$coalesce(p_purchased_at, public.manila_today())$r$);
  if md5(v_new) is distinct from '9a56518afa5535a60e2943846b06da0e' then raise exception 's144: the record_inventory_receipt_v1 patch did not produce the expected body (md5 %)', md5(v_new) using errcode = '55000'; end if;
  execute format($e$create or replace function public.record_inventory_receipt_v1(p_item_id uuid, p_packs numeric, p_unit_cost numeric, p_supplier text, p_purchased_at date, p_receipt_path text, p_shopping_list_id uuid, p_idempotency_key text, p_supplier_id uuid default null, p_note text default null)
    returns jsonb language plpgsql security definer set search_path = '' as %L$e$, v_new);
end $g$;

-- 2. Telegram OCR restock
do $g$
declare v_src text; v_new text;
begin
  select replace(p.prosrc, chr(13), '') into v_src from pg_proc p where p.oid = to_regprocedure('public.apply_inventory_purchase(uuid,numeric,numeric,text,date,uuid,uuid)');
  if md5(v_src) = 'ddbc3068bc74617c9a3b06dcacf0a4c2' then raise notice 's144: apply_inventory_purchase already carries this change'; return; end if;
  v_new := replace(v_src, $f$coalesce(p_purchased_at, current_date)$f$, $r$coalesce(p_purchased_at, public.manila_today())$r$);
  if md5(v_new) is distinct from 'ddbc3068bc74617c9a3b06dcacf0a4c2' then raise exception 's144: the apply_inventory_purchase patch did not produce the expected body (md5 %)', md5(v_new) using errcode = '55000'; end if;
  execute format($e$create or replace function public.apply_inventory_purchase(p_item_id uuid, p_qty numeric, p_unit_cost numeric, p_supplier text, p_purchased_at date, p_txn_id uuid, p_supplier_id uuid default null)
    returns jsonb language plpgsql security definer set search_path = '' as %L$e$, v_new);
end $g$;

revoke all on function public.record_inventory_receipt_v1(uuid, numeric, numeric, text, date, text, uuid, text, uuid, text) from public, anon, service_role;
grant execute on function public.record_inventory_receipt_v1(uuid, numeric, numeric, text, date, text, uuid, text, uuid, text) to authenticated;
revoke all on function public.apply_inventory_purchase(uuid, numeric, numeric, text, date, uuid, uuid) from public, anon, authenticated;
grant execute on function public.apply_inventory_purchase(uuid, numeric, numeric, text, date, uuid, uuid) to service_role;
