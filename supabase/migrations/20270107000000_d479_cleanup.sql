-- Release d479_cleanup_20270107: two minor audit findings of D-479 (receipt scan).
-- 1. A 'new' line whose name is an existing movement-controlled item answered with a raw error. It now answers bad_lines / controlled_item (as a 'stock' line does).
-- 2. An undone scan still held its file ("receipt_in_use: Inventory"). The expense receipt gate now skips scan_undone, as it skips cancelled.
-- Each body changes by one replace, md5-guarded both ways. create or replace keeps the grants. No begin/commit: the apply script wraps the file.
-- Rollback: supabase/rollbacks/20270107000000_d479_cleanup.sql

do $g$
declare v_src text; v_new text;
  v_old text := $o$'unit', btrim(coalesce(nullif(v_ni ->> 'unit', ''), 'pc')));$o$;
  v_rep text := $n$'unit', btrim(coalesce(nullif(v_ni ->> 'unit', ''), 'pc')));
        -- the post reuses an active item with this name: if that item is movement-controlled, refuse here, as for kind 'stock'
        if not public.inventory_human_authorized(p_d.property_id) and exists (select 1 from public.inventory_items x where x.property_id = p_d.property_id and x.is_active
             and lower(btrim(x.name)) = lower(v_ni ->> 'name') and x.movement_controlled_at is not null) then
          return jsonb_build_object('ok', false, 'error', 'bad_lines', 'line_no', v_no, 'reason', 'controlled_item');
        end if;$n$;
begin
  select replace(p.prosrc, chr(13), '') into v_src from pg_proc p where p.oid = to_regprocedure('public.s_d479_scan_check_v1(public.inventory_receipt_drafts,jsonb,jsonb,boolean)');
  if md5(v_src) = '14e15442a48a43b72f5c4c32cecce9f6' then raise notice 'd479 cleanup: s_d479_scan_check_v1 is already patched'; return; end if;
  if md5(v_src) is distinct from 'c030de9b5e81e482f2afb6571a5d3641' then raise exception 'd479 cleanup: s_d479_scan_check_v1 is not the expected body (md5 %)', md5(v_src) using errcode = '55000'; end if;
  v_new := replace(v_src, v_old, replace(v_rep, chr(13), ''));
  if md5(v_new) is distinct from '14e15442a48a43b72f5c4c32cecce9f6' then raise exception 'd479 cleanup: the s_d479_scan_check_v1 patch did not come out as expected (md5 %)', md5(v_new) using errcode = '55000'; end if;
  execute format($e$create or replace function public.s_d479_scan_check_v1(p_d public.inventory_receipt_drafts, p_lines jsonb, p_payment jsonb, p_need_method boolean)
    returns jsonb language plpgsql security definer set search_path = '' as %L$e$, v_new);
end $g$;

do $g$
declare v_src text; v_new text;
  v_old text := $o$d.receipt_path = p_path and d.status <> 'cancelled'$o$;
  v_rep text := $n$d.receipt_path = p_path and d.status not in ('cancelled', 'scan_undone')$n$;
begin
  select replace(p.prosrc, chr(13), '') into v_src from pg_proc p where p.oid = to_regprocedure('public.s_expense_receipt_gate_v1(uuid,text,uuid)');
  if md5(v_src) = '4a1f0826491ecc954653de5c5b3f88ea' then raise notice 'd479 cleanup: s_expense_receipt_gate_v1 is already patched'; return; end if;
  if md5(v_src) is distinct from '0a7fba8b969efba14c3fd2a6cce2bfbc' then raise exception 'd479 cleanup: s_expense_receipt_gate_v1 is not the expected body (md5 %)', md5(v_src) using errcode = '55000'; end if;
  v_new := replace(v_src, v_old, replace(v_rep, chr(13), ''));
  if md5(v_new) is distinct from '4a1f0826491ecc954653de5c5b3f88ea' then raise exception 'd479 cleanup: the s_expense_receipt_gate_v1 patch did not come out as expected (md5 %)', md5(v_new) using errcode = '55000'; end if;
  execute format($e$create or replace function public.s_expense_receipt_gate_v1(p_prop uuid, p_path text, p_self uuid)
    returns jsonb language plpgsql security definer set search_path = '' as %L$e$, v_new);
end $g$;
