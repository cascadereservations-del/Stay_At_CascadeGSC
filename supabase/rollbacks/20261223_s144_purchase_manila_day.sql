-- Rollback of release s144_purchase_manila_day_20261223. Restores the current_date fallback in record_inventory_receipt_v1 (md5 d190f6b6051be034e9e9babb99cbbf56)
-- and apply_inventory_purchase (md5 d8b04844b3f9c654c6355a1958694402). Writes no data: purchases dated while the release was live keep their dates.
-- Guard: each live body is this release's or already the earlier one; 55000 on anything else. Grants restated (same signatures).
-- run-sql-on-host.sh does NOT wrap a file: this script carries its own begin/commit, so a failed guard or statement leaves nothing half-rolled-back.

begin;

do $g$
declare v text;
begin
  select md5(replace(p.prosrc, chr(13), '')) into v from pg_proc p where p.oid = to_regprocedure('public.record_inventory_receipt_v1(uuid,numeric,numeric,text,date,text,uuid,text,uuid,text)');
  if v is null then raise exception 's144 rollback: record_inventory_receipt_v1 is missing' using errcode = '55000'; end if;
  if v is distinct from '9a56518afa5535a60e2943846b06da0e' and v is distinct from 'd190f6b6051be034e9e9babb99cbbf56' then
    raise exception 's144 rollback: record_inventory_receipt_v1 is neither this release nor the body before it (md5 %)', v using errcode = '55000';
  end if;
  select md5(replace(p.prosrc, chr(13), '')) into v from pg_proc p where p.oid = to_regprocedure('public.apply_inventory_purchase(uuid,numeric,numeric,text,date,uuid,uuid)');
  if v is null then raise exception 's144 rollback: apply_inventory_purchase is missing' using errcode = '55000'; end if;
  if v is distinct from 'ddbc3068bc74617c9a3b06dcacf0a4c2' and v is distinct from 'd8b04844b3f9c654c6355a1958694402' then
    raise exception 's144 rollback: apply_inventory_purchase is neither this release nor the body before it (md5 %)', v using errcode = '55000';
  end if;
end $g$;

do $g$
declare v_src text; v_new text;
begin
  select replace(p.prosrc, chr(13), '') into v_src from pg_proc p where p.oid = to_regprocedure('public.record_inventory_receipt_v1(uuid,numeric,numeric,text,date,text,uuid,text,uuid,text)');
  if md5(v_src) = 'd190f6b6051be034e9e9babb99cbbf56' then raise notice 's144 rollback: record_inventory_receipt_v1 is already the earlier body'; return; end if;
  v_new := replace(v_src, $f$values (p_item_id, coalesce(p_purchased_at, public.manila_today()), v_units,$f$, $r$values (p_item_id, coalesce(p_purchased_at, current_date), v_units,$r$);
  if md5(v_new) is distinct from 'd190f6b6051be034e9e9babb99cbbf56' then raise exception 's144 rollback: the record_inventory_receipt_v1 patch did not produce the expected body (md5 %)', md5(v_new) using errcode = '55000'; end if;
  execute format($e$create or replace function public.record_inventory_receipt_v1(p_item_id uuid, p_packs numeric, p_unit_cost numeric, p_supplier text, p_purchased_at date, p_receipt_path text, p_shopping_list_id uuid, p_idempotency_key text, p_supplier_id uuid default null, p_note text default null)
    returns jsonb language plpgsql security definer set search_path = '' as %L$e$, v_new);
end $g$;

do $g$
declare v_src text; v_new text;
begin
  select replace(p.prosrc, chr(13), '') into v_src from pg_proc p where p.oid = to_regprocedure('public.apply_inventory_purchase(uuid,numeric,numeric,text,date,uuid,uuid)');
  if md5(v_src) = 'd8b04844b3f9c654c6355a1958694402' then raise notice 's144 rollback: apply_inventory_purchase is already the earlier body'; return; end if;
  v_new := replace(v_src, $f$v_sid, coalesce(p_purchased_at, public.manila_today()), v_upp,$f$, $r$v_sid, coalesce(p_purchased_at, current_date), v_upp,$r$);
  if md5(v_new) is distinct from 'd8b04844b3f9c654c6355a1958694402' then raise exception 's144 rollback: the apply_inventory_purchase patch did not produce the expected body (md5 %)', md5(v_new) using errcode = '55000'; end if;
  execute format($e$create or replace function public.apply_inventory_purchase(p_item_id uuid, p_qty numeric, p_unit_cost numeric, p_supplier text, p_purchased_at date, p_txn_id uuid, p_supplier_id uuid default null)
    returns jsonb language plpgsql security definer set search_path = '' as %L$e$, v_new);
end $g$;

revoke all on function public.record_inventory_receipt_v1(uuid, numeric, numeric, text, date, text, uuid, text, uuid, text) from public, anon, service_role;
grant execute on function public.record_inventory_receipt_v1(uuid, numeric, numeric, text, date, text, uuid, text, uuid, text) to authenticated;
revoke all on function public.apply_inventory_purchase(uuid, numeric, numeric, text, date, uuid, uuid) from public, anon, authenticated;
grant execute on function public.apply_inventory_purchase(uuid, numeric, numeric, text, date, uuid, uuid) to service_role;

commit;
