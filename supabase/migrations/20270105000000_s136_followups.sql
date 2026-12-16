-- Session 136, follow-ups to s136_stock_flags_supply_reminders_20270104 (that migration is live and is not edited): release s136_followups_20270105.
-- NOT APPLIED. Rollback: supabase/rollbacks/20270105_s136_followups.sql. pgTAP: supabase/tests/database/s136_cleanup.sql.
--   1. kpi_tab_v1 (live body: s127 + the s134 costs line; no later migration replaces it): the KPI inventory figure low_now skips Optional items, like the five other low-stock readers s136 patched.
--      PATCHED in place (pg_get_functiondef of the LIVE body, pattern replaced, occurrence count asserted, 55000 if it differs, a body already patched is skipped), the pattern of s136 section 2.
--      Nothing else in the body changes; the only low-stock text in it is `low_now` (s127 line 382). Grants restated (ML-21): authenticated only.
--   2. inventory_item_flags_v1(uuid, boolean, boolean): the manage_inventory check now runs BEFORE the row lock. A caller who may not edit the item can no longer take `for update` on it
--      (it queued behind, or blocked, a stock write). Same messages and return shapes: the item is read unlocked for its property, authorization is judged, then the row is locked and read again.
--      A row deleted between the two reads is answered {ok:false, reason:'not_found'} (the caller is authorized for its property by then). Grants and comment restated.

begin;

-- 0. guards -----------------------------------------------------------------------------------------------------------------------------------------------------------------------
do $g$
declare r record;
begin
  for r in select * from (values ('public.kpi_tab_v1(uuid,date)'), ('public.inventory_item_flags_v1(uuid,boolean,boolean)'), ('public.current_staff_authorized(text,uuid)')) t(sig) loop
    if to_regprocedure(r.sig) is null then raise exception using errcode = '55000', message = 's136 followups: ' || r.sig || ' is missing: apply 20270104000000_s136_stock_flags_supply_reminders.sql first'; end if;
  end loop;
  if not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'inventory_items' and column_name = 'is_optional') then
    raise exception using errcode = '55000', message = 's136 followups: inventory_items.is_optional is missing: apply 20270104000000_s136_stock_flags_supply_reminders.sql first';
  end if;
end $g$;

-- 1. kpi_tab_v1: low_now skips Optional items ---------------------------------------------------------------------------------------------------------------------------------------
do $k$
declare
  v_def text; v_old integer; v_new integer;
  c_rule_old constant text := 'i.is_active and i.reorder_below is not null and i.qty_on_hand <= i.reorder_below';
  c_rule_new constant text := 'i.is_active and not i.is_optional and i.reorder_below is not null and i.qty_on_hand <= i.reorder_below';
begin
  v_def := replace(pg_get_functiondef(to_regprocedure('public.kpi_tab_v1(uuid,date)')), chr(13), '');
  v_new := (length(v_def) - length(replace(v_def, c_rule_new, ''))) / length(c_rule_new);
  v_old := (length(v_def) - length(replace(v_def, c_rule_old, ''))) / length(c_rule_old);
  if v_new = 1 then
    raise notice 's136 followups: kpi_tab_v1 already carries the Optional rule (skipped)';
  else
    if v_new <> 0 or v_old <> 1 then
      raise exception using errcode = '55000', message = format('s136 followups: kpi_tab_v1 found the old text %s times and the new text %s times, expected 1 and 0: re-cut it from the live body', v_old, v_new);
    end if;
    execute replace(v_def, c_rule_old, c_rule_new);
    v_def := replace(pg_get_functiondef(to_regprocedure('public.kpi_tab_v1(uuid,date)')), chr(13), '');
    if (length(v_def) - length(replace(v_def, c_rule_new, ''))) / length(c_rule_new) <> 1
       or (length(v_def) - length(replace(v_def, c_rule_old, ''))) / length(c_rule_old) <> 0 then
      raise exception using errcode = '55000', message = 's136 followups: kpi_tab_v1 did not produce the expected body';
    end if;
  end if;
end $k$;

-- 2. inventory_item_flags_v1: authorize first, lock second --------------------------------------------------------------------------------------------------------------------------
-- A missing item is judged on the caller's own first property, so "not_found" is never shown to someone who could not edit anything (unchanged).
create or replace function public.inventory_item_flags_v1(p_item_id uuid, p_optional boolean, p_critical boolean)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_prop uuid; v_was_opt boolean; v_was_crit boolean; v_opt boolean; v_crit boolean;
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  select i.property_id into v_prop from public.inventory_items i where i.id = p_item_id;
  if not found then
    if coalesce(public.current_staff_authorized('manage_inventory', (select s.property_id from public.staff_property_access s where s.user_id = v_uid order by s.property_id limit 1)), false) then
      return jsonb_build_object('ok', false, 'reason', 'not_found');
    end if;
    return jsonb_build_object('ok', false, 'reason', 'not_authorized');
  end if;
  if not coalesce(public.current_staff_authorized('manage_inventory', v_prop), false) then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  select i.is_optional, i.is_critical into v_was_opt, v_was_crit from public.inventory_items i where i.id = p_item_id and i.property_id = v_prop for update;
  if not found then return jsonb_build_object('ok', false, 'reason', 'not_found'); end if;
  v_opt := coalesce(p_optional, v_was_opt);
  v_crit := coalesce(p_critical, v_was_crit);
  if v_opt and v_crit then return jsonb_build_object('ok', false, 'reason', 'optional_and_critical'); end if;
  if v_opt is distinct from v_was_opt or v_crit is distinct from v_was_crit then
    update public.inventory_items set is_optional = v_opt, is_critical = v_crit, updated_at = now(), updated_by = v_uid where id = p_item_id;
  end if;
  return jsonb_build_object('ok', true, 'item_id', p_item_id, 'optional', v_opt, 'critical', v_crit);
end $$;

-- 3. grants and comments (ML-21: restated, rehearsal restores are --no-acl) ---------------------------------------------------------------------------------------------------------
revoke all on function public.kpi_tab_v1(uuid, date) from public, anon, service_role;
grant execute on function public.kpi_tab_v1(uuid, date) to authenticated;
revoke all on function public.inventory_item_flags_v1(uuid, boolean, boolean) from public, anon, service_role;
grant execute on function public.inventory_item_flags_v1(uuid, boolean, boolean) to authenticated;
comment on function public.inventory_item_flags_v1(uuid, boolean, boolean) is 's136: manage_inventory (owner, admin), checked before the row is locked. Sets Optional / Critical (null = leave as is). {ok:true, item_id, optional, critical} or {ok:false, reason: not_authorized | not_found | optional_and_critical}.';

-- forward check --------------------------------------------------------------------------------------------------------------------------------------------------------------
do $f$
declare v_kpi text := pg_get_functiondef('public.kpi_tab_v1(uuid,date)'::regprocedure); v_fl text := pg_get_functiondef('public.inventory_item_flags_v1(uuid,boolean,boolean)'::regprocedure);
begin
  if position('i.is_active and not i.is_optional and i.reorder_below' in v_kpi) = 0 then raise exception 's136 followups: kpi_tab_v1 was not patched'; end if;
  if position('for update' in v_fl) <= position('current_staff_authorized(''manage_inventory'', v_prop)' in v_fl) or position('current_staff_authorized(''manage_inventory'', v_prop)' in v_fl) = 0 then
    raise exception 's136 followups: inventory_item_flags_v1 still locks before it authorizes'; end if;
  if has_function_privilege('anon', 'public.kpi_tab_v1(uuid,date)', 'execute') or has_function_privilege('anon', 'public.inventory_item_flags_v1(uuid,boolean,boolean)', 'execute')
     or not has_function_privilege('authenticated', 'public.kpi_tab_v1(uuid,date)', 'execute') or not has_function_privilege('authenticated', 'public.inventory_item_flags_v1(uuid,boolean,boolean)', 'execute') then
    raise exception 's136 followups: grants are wrong'; end if;
end $f$;

commit;
