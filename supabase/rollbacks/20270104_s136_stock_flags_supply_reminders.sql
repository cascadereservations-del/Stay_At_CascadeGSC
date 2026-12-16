-- Rollback of s136_stock_flags_supply_reminders_20270104 (migration 20270104000000_s136_stock_flags_supply_reminders.sql).
-- Unschedules the three supply jobs, drops the critical-out trigger, puts the low-stock rule back in the six patched functions by the reverse pattern replacement (each count asserted,
-- 55000 if it differs, a body already back is skipped), recreates s_inventory_low_task on its s84 columns, drops the s136 functions and the two tables, then the two columns.
-- DATA LOSS by design: every Optional / Critical flag and every supply reminder row (the shopping-list rows and Follow-ups tasks the reminders opened stay).
-- If 20270105000000_s136_followups.sql was applied, run its rollback (20270105_s136_followups.sql) FIRST: the post-check below stops this one while kpi_tab_v1 still reads is_optional.
-- Roll the Staff app and notify-staff-supply back first: they call these functions and read supply_reminders.
begin;

do $cron$
declare j text;
begin
  if to_regclass('cron.job') is null then return; end if;
  foreach j in array array['supply-arrival-1600', 'supply-daily-0700', 'supply-sunday-1700'] loop
    if exists (select 1 from cron.job where jobname = j) then perform cron.unschedule(j); end if;
  end loop;
end $cron$;

drop trigger if exists s_supply_critical_out on public.inventory_items;

-- the readers first, so nothing reads the columns once they are gone
do $p$
declare
  r record; v_def text; v_old integer; v_new integer;
  c_rule_old constant text := 'i.is_active and i.reorder_below is not null and i.qty_on_hand <= i.reorder_below';
  c_rule_new constant text := 'i.is_active and not i.is_optional and i.reorder_below is not null and i.qty_on_hand <= i.reorder_below';
begin
  for r in select * from (values
    (1, 'public.staff_home_v1(uuid)', c_rule_old, c_rule_new, 1),
    (2, 'public.notices_v1(uuid)', c_rule_old, c_rule_new, 1),
    (3, 'public.s_inventory_low_task_v1()', c_rule_old, c_rule_new, 2),
    (4, 'public.system_tasks_expire_v1(timestamp with time zone)', c_rule_old, c_rule_new, 1),
    (5, 'public.get_admin_overview_v1(uuid)', c_rule_old, c_rule_new, 2),
    (6, 'public.get_inventory_catalogue_v1(uuid)', '''attention'', (i.reorder_below is not null and i.qty_on_hand <= i.reorder_below)',
                                                    '''attention'', (not i.is_optional and i.reorder_below is not null and i.qty_on_hand <= i.reorder_below)', 1),
    (7, 'public.get_inventory_catalogue_v1(uuid)', '''par'', i.par_qty, ''location'', i.location,',
                                                    '''par'', i.par_qty, ''location'', i.location, ''optional'', i.is_optional, ''critical'', i.is_critical,', 1)
  ) t(n, sig, old_txt, new_txt, want) order by n loop
    if to_regprocedure(r.sig) is null then raise exception using errcode = '55000', message = 'rollback s136: ' || r.sig || ' is missing'; end if;
    v_def := replace(pg_get_functiondef(to_regprocedure(r.sig)), chr(13), '');
    v_new := (length(v_def) - length(replace(v_def, r.new_txt, ''))) / length(r.new_txt);
    v_old := (length(v_def) - length(replace(v_def, r.old_txt, ''))) / length(r.old_txt);
    if v_new = 0 and v_old = r.want then
      raise notice 'rollback s136: % change % is already back (skipped)', r.sig, r.n;
      continue;
    end if;
    if v_new <> r.want then
      raise exception using errcode = '55000', message = format('rollback s136: %s change %s found the new text %s times, expected %s: put the body back by hand', r.sig, r.n, v_new, r.want);
    end if;
    execute replace(v_def, r.new_txt, r.old_txt);
  end loop;
end $p$;

drop trigger if exists s_inventory_low_task on public.inventory_items;
create trigger s_inventory_low_task
  after insert or update of qty_on_hand, reorder_below, is_active on public.inventory_items
  for each statement execute function public.s_inventory_low_task_v1();

drop function if exists public.supply_sunday_v1(date, uuid);
drop function if exists public.supply_daily_v1(date, uuid);
drop function if exists public.supply_arrival_v1(date, uuid);
drop function if exists public.s_supply_critical_out_v1();
drop function if exists public.supply_reminders_today_v1(uuid);
drop function if exists public.supply_remind_v1(uuid, uuid[], text);
drop function if exists public.inventory_item_flags_v1(uuid, boolean, boolean);
drop function if exists public.supply_push_v1(uuid[]);
drop function if exists public.supply_names_v1(text[]);
drop function if exists public.supply_push_due_v1(timestamptz);
drop table if exists public.supply_low_state;
drop table if exists public.supply_reminders;

alter table public.inventory_items drop constraint if exists inventory_items_optional_not_critical;
alter table public.inventory_items drop column if exists is_critical;
alter table public.inventory_items drop column if exists is_optional;

-- the grants of the patched functions as the migrations that made them left them (create or replace keeps them; restated)
revoke all on function public.staff_home_v1(uuid) from public, anon;
grant execute on function public.staff_home_v1(uuid) to authenticated, service_role;
revoke all on function public.notices_v1(uuid) from public, anon;
grant execute on function public.notices_v1(uuid) to authenticated, service_role;
revoke all on function public.s_inventory_low_task_v1() from public, anon, authenticated, service_role;
revoke all on function public.system_tasks_expire_v1(timestamp with time zone) from public, anon, authenticated;
grant execute on function public.system_tasks_expire_v1(timestamp with time zone) to service_role;

-- post-check: nothing the release added is left, and the readers are back on the old rule
do $c$
declare r record;
begin
  if exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'inventory_items' and column_name in ('is_optional', 'is_critical'))
     or exists (select 1 from pg_constraint where conname = 'inventory_items_optional_not_critical')
     or to_regclass('public.supply_reminders') is not null or to_regclass('public.supply_low_state') is not null then
    raise exception 'rollback s136: a column, constraint or table of the release is still there' using errcode = '55000'; end if;
  if exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public'
              and p.proname in ('supply_sunday_v1', 'supply_daily_v1', 'supply_arrival_v1', 's_supply_critical_out_v1', 'supply_reminders_today_v1', 'supply_remind_v1',
                                'inventory_item_flags_v1', 'supply_push_v1', 'supply_names_v1', 'supply_push_due_v1')) then
    raise exception 'rollback s136: a function of the release is still there' using errcode = '55000'; end if;
  if exists (select 1 from pg_trigger where tgname = 's_supply_critical_out' and tgrelid = 'public.inventory_items'::regclass and not tgisinternal) then
    raise exception 'rollback s136: trigger s_supply_critical_out is still there' using errcode = '55000'; end if;
  if exists (select 1 from information_schema.triggered_update_columns where trigger_name = 's_inventory_low_task' and event_object_table = 'inventory_items' and event_object_column = 'is_optional') then
    raise exception 'rollback s136: trigger s_inventory_low_task still fires on is_optional' using errcode = '55000'; end if;
  if to_regclass('cron.job') is not null and exists (select 1 from cron.job where jobname in ('supply-arrival-1600', 'supply-daily-0700', 'supply-sunday-1700')) then
    raise exception 'rollback s136: a supply cron job is still scheduled' using errcode = '55000'; end if;
  for r in select sig from (values ('public.staff_home_v1(uuid)'), ('public.notices_v1(uuid)'), ('public.s_inventory_low_task_v1()'), ('public.system_tasks_expire_v1(timestamp with time zone)'),
                                   ('public.get_admin_overview_v1(uuid)'), ('public.get_inventory_catalogue_v1(uuid)'), ('public.kpi_tab_v1(uuid,date)')) t(sig) loop
    if position('is_optional' in pg_get_functiondef(to_regprocedure(r.sig))) > 0 then
      raise exception 'rollback s136: % still reads is_optional', r.sig using errcode = '55000'; end if;
  end loop;
end $c$;

commit;
