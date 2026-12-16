-- Rollback of s136_followups_20270105 (migration 20270105000000_s136_followups.sql). Run by hand, only on the owner's word.
-- Puts kpi_tab_v1 back by the reverse pattern replacement (count asserted, 55000 if it differs, a body already back is skipped) and restores inventory_item_flags_v1 to the 20270104000000 body
-- (the row lock before the authorization check). The rollback of 20270104 (which drops the flags function and the is_optional column) must run AFTER this one,
-- and so must the rollback of s134 (20261204_s134_expenses.sql), whose md5 guard refuses the kpi_tab_v1 body this release writes.
begin;

do $k$
declare
  v_def text; v_old integer; v_new integer;
  c_rule_old constant text := 'i.is_active and i.reorder_below is not null and i.qty_on_hand <= i.reorder_below';
  c_rule_new constant text := 'i.is_active and not i.is_optional and i.reorder_below is not null and i.qty_on_hand <= i.reorder_below';
begin
  if to_regprocedure('public.kpi_tab_v1(uuid,date)') is null then raise exception using errcode = '55000', message = 'rollback s136 followups: kpi_tab_v1 is missing'; end if;
  v_def := replace(pg_get_functiondef(to_regprocedure('public.kpi_tab_v1(uuid,date)')), chr(13), '');
  v_new := (length(v_def) - length(replace(v_def, c_rule_new, ''))) / length(c_rule_new);
  v_old := (length(v_def) - length(replace(v_def, c_rule_old, ''))) / length(c_rule_old);
  if v_new = 0 and v_old = 1 then
    raise notice 'rollback s136 followups: kpi_tab_v1 is already back (skipped)';
  else
    if v_new <> 1 then
      raise exception using errcode = '55000', message = format('rollback s136 followups: kpi_tab_v1 found the new text %s times, expected 1: put the body back by hand', v_new);
    end if;
    execute replace(v_def, c_rule_new, c_rule_old);
  end if;
end $k$;

create or replace function public.inventory_item_flags_v1(p_item_id uuid, p_optional boolean, p_critical boolean)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_prop uuid; v_was_opt boolean; v_was_crit boolean; v_opt boolean; v_crit boolean;
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  select i.property_id, i.is_optional, i.is_critical into v_prop, v_was_opt, v_was_crit from public.inventory_items i where i.id = p_item_id for update;
  if not found then
    if coalesce(public.current_staff_authorized('manage_inventory', (select s.property_id from public.staff_property_access s where s.user_id = v_uid order by s.property_id limit 1)), false) then
      return jsonb_build_object('ok', false, 'reason', 'not_found');
    end if;
    return jsonb_build_object('ok', false, 'reason', 'not_authorized');
  end if;
  if not coalesce(public.current_staff_authorized('manage_inventory', v_prop), false) then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  v_opt := coalesce(p_optional, v_was_opt);
  v_crit := coalesce(p_critical, v_was_crit);
  if v_opt and v_crit then return jsonb_build_object('ok', false, 'reason', 'optional_and_critical'); end if;
  if v_opt is distinct from v_was_opt or v_crit is distinct from v_was_crit then
    update public.inventory_items set is_optional = v_opt, is_critical = v_crit, updated_at = now(), updated_by = v_uid where id = p_item_id;
  end if;
  return jsonb_build_object('ok', true, 'item_id', p_item_id, 'optional', v_opt, 'critical', v_crit);
end $$;

revoke all on function public.kpi_tab_v1(uuid, date) from public, anon, service_role;
grant execute on function public.kpi_tab_v1(uuid, date) to authenticated;
revoke all on function public.inventory_item_flags_v1(uuid, boolean, boolean) from public, anon, service_role;
grant execute on function public.inventory_item_flags_v1(uuid, boolean, boolean) to authenticated;
comment on function public.inventory_item_flags_v1(uuid, boolean, boolean) is 's136: manage_inventory (owner, admin). Sets Optional / Critical (null = leave as is). {ok:true, item_id, optional, critical} or {ok:false, reason: not_authorized | not_found | optional_and_critical}.';

-- post-check: the old bodies are back
do $c$
declare v_fl text := pg_get_functiondef('public.inventory_item_flags_v1(uuid,boolean,boolean)'::regprocedure);
begin
  if position('i.is_active and not i.is_optional and i.reorder_below' in pg_get_functiondef('public.kpi_tab_v1(uuid,date)'::regprocedure)) > 0 then
    raise exception 'rollback s136 followups: kpi_tab_v1 still carries the Optional rule' using errcode = '55000'; end if;
  if position('for update' in v_fl) = 0 or position('for update' in v_fl) > position('current_staff_authorized(''manage_inventory'', v_prop)' in v_fl) then
    raise exception 'rollback s136 followups: inventory_item_flags_v1 is not the 20270104 body' using errcode = '55000'; end if;
end $c$;

commit;
