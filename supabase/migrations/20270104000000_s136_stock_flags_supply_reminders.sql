-- Session 136, items 1 and 2 (SQL, Staff app): release s136_stock_flags_supply_reminders_20270104. Contract: s136-contract.md "Database" (approved by Lloyd 2026-12-16, "Start items 1 and 2").
-- NOT APPLIED. Rollback: supabase/rollbacks/20270104_s136_stock_flags_supply_reminders.sql. pgTAP: supabase/tests/database/s136_stock_flags_supply_reminders.sql.
-- Two stock flags (Optional, Critical) and supply reminders (one a staff member sends, five the server sends by itself), each with at most one Web Push.
--
-- WHAT IT ADDS
--   cols   inventory_items.is_optional, inventory_items.is_critical   boolean not null default false; check inventory_items_optional_not_critical: never both.
--          Optional = the item never raises a low or out alert (it still appears in the Sunday count). Critical = everyone is told the moment it reaches zero.
--   table  supply_reminders     one row per item told about (or per shopping row for proposed_stale). RLS on; service_role only (select, update: the edge function reads the rows
--                               and stamps pushed_at / push_status). kind staff | arrival | critical_out | daily_low | sunday_count | proposed_stale.
--                               ref groups and dedupes: staff = one id per supply_remind_v1 call (the rows of one call), arrival = the stay uid, daily_low = the Manila date,
--                               sunday_count = the ISO week, proposed_stale = the shopping row id, critical_out = null. note: the staff member's note (trimmed, at most 200 characters).
--                               push_due_at: when the push may go (21:00 to 07:00 Manila is quiet: the next 07:00). push_status: queued | no_push (set here), then the edge function's word.
--   table  supply_low_state     item_id pk, property_id, low_since: the items already told as low by the 07:00 job ("newly low" = low now and not in here). Closed: no grant.
--   staff  inventory_item_flags_v1(p_item_id, p_optional, p_critical)     manage_inventory (owner, admin) else {ok:false, reason:'not_authorized'}. null = leave as is.
--                                                                          {ok:false, reason:'optional_and_critical' | 'not_found'} or {ok:true, item_id, optional, critical}.
--          supply_remind_v1(p_property_id, p_item_ids, p_note)             read_operations (every active staff role) else not_authorized. 1 to 10 active items of the property,
--                                                                          else bad_items. Each item once per 6 hours: {ok:true, sent:[item_id], skipped:[{item_id, next_at}],
--                                                                          push:'now'|'deferred'} or, none left, {ok:false, reason:'too_soon', next_at, skipped}. Adds each sent
--                                                                          item to the shopping list as proposed (the Running low rule; skipped when already proposed or approved),
--                                                                          opens ONE Follow-ups task (system_task_open_v1 kind supply_reminder) and asks for ONE push to owners and admins.
--          supply_reminders_today_v1(p_property_id)                        read_operations, anyone else 42501. Today's (Manila) staff reminders, newest first:
--                                                                          [{at, by_name, items:[{item_id, name, level:'low'|'out'}], note}]; an item back above its reorder
--                                                                          level drops out, and a reminder with no item left drops out.
--   internal (granted to nobody; the definer functions, the trigger and the cron jobs run as the owner)
--          supply_push_due_v1(timestamptz)   the time a push may go: the same time, or the next 07:00 Manila inside 21:00 to 07:00.
--          supply_names_v1(text[])           "A, B, C and N more" (the task title).
--          supply_push_v1(uuid[])            asks notify-staff-supply for those rows (net.http_post, vault secret cascade_cron_shared_secret, the pattern of ops_notices_push_trg in
--                                            20261016000000_s82_inbox_push.sql). Only the Cascade house property: a fixture on another property never reaches the live function.
--                                            No net, no vault secret, another property: no push and push_status no_push, never an error.
--          s_supply_critical_out_v1()        trigger s_supply_critical_out (after update of qty_on_hand, per row): a critical, active item that goes from above 0 to 0 or less writes
--                                            one critical_out row and asks for the push at once (deferred to 07:00 in quiet hours). Never blocks the update (warning only).
--          supply_arrival_v1(date, uuid)     pg_cron supply-arrival-1600 (08:00 UTC = 16:00 Manila): for each confirmed stay checking in tomorrow, the items low now; one set per stay.
--          supply_daily_v1(date, uuid)       pg_cron supply-daily-0700 (23:00 UTC = 07:00 Manila): sends the deferred pushes, then daily_low (low now, not in supply_low_state;
--                                            supply_low_state follows) and proposed_stale (shopping rows still proposed after 48 hours, once per row).
--          supply_sunday_v1(date, uuid)      pg_cron supply-sunday-1700 (Sunday 09:00 UTC = Sunday 17:00 Manila): active items, optional included, not counted in 7 days
--                                            (the catalogue's countedAt: a reconcile movement or a Telegram count), once per item per ISO week.
--          Each job runs each active property in its own exception block (one that raises is skipped with a warning) and writes nothing when there is nothing to say.
--          Audience: staff, daily_low, proposed_stale = owners and admins; arrival, critical_out, sunday_count = everyone (the edge function picks the phones).
--   PATCHED in place (pg_get_functiondef of the LIVE body, pattern replaced, each occurrence count asserted, 55000 if it differs, a body already patched is skipped):
--          low-stock rule `i.is_active and i.reorder_below is not null and i.qty_on_hand <= i.reorder_below` becomes `i.is_active and not i.is_optional and i.reorder_below is not null and i.qty_on_hand <= i.reorder_below` in
--            staff_home_v1(uuid) 1, notices_v1(uuid) 1, s_inventory_low_task_v1() 2, system_tasks_expire_v1(timestamptz) 1, get_admin_overview_v1(uuid) 2
--            (latest bodies: 20261025000000_s91_actions.sql (+ s119, s120 guest count, cf_confirm_flow patches elsewhere), 20261017000000_s84_inventory.sql,
--            20261116000000_s117_self_closing_warnings.sql, 20261213000000_turnover_who_is_inside.sql).
--          get_inventory_catalogue_v1(uuid) (20261125000000_s125_add_item.sql + the s132 usage patch): 'attention' low part skips optional items (1), and each item gains 'optional', 'critical' (1).
--          trigger s_inventory_low_task recreated: also fires on update of is_optional.
--   NOT touched: save_shopping_item_v1, inventory_item_update_v1, the Sunday count list, every other low-stock reader.

begin;

-- 0. guards -----------------------------------------------------------------------------------------------------------------------------------------------------------------------
do $g$
declare r record;
begin
  for r in select * from (values ('public.inventory_items'), ('public.inventory_shopping_list'), ('public.follow_up_tasks'), ('public.properties'), ('public.calendar_events'),
                                  ('public.staff_property_access'), ('public.inventory_stock_movements'), ('public.inventory_audit_log')) t(rel) loop
    if to_regclass(r.rel) is null then raise exception using errcode = '55000', message = 's136: ' || r.rel || ' is missing: apply the earlier releases first'; end if;
  end loop;
  for r in select * from (values ('public.staff_home_v1(uuid)'), ('public.notices_v1(uuid)'), ('public.s_inventory_low_task_v1()'), ('public.system_tasks_expire_v1(timestamp with time zone)'),
                                  ('public.get_admin_overview_v1(uuid)'), ('public.get_inventory_catalogue_v1(uuid)'), ('public.current_staff_authorized(text,uuid)'),
                                  ('public.system_task_open_v1(uuid,text,text,text,text,text)'), ('public.manila_today()'), ('public.s_inventory_actor_name_v1(uuid)'),
                                  ('public.staff_redact_v1(text)')) t(sig) loop
    if to_regprocedure(r.sig) is null then raise exception using errcode = '55000', message = 's136: ' || r.sig || ' is missing: apply the earlier releases first'; end if;
  end loop;
  if not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'inventory_items' and column_name = 'property_id')
     or not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'inventory_items' and column_name = 'updated_by')
     or not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'inventory_items' and column_name = 'par_qty') then
    raise exception using errcode = '55000', message = 's136: inventory_items lacks property_id, updated_by or par_qty (s84 and s124 applied?)';
  end if;
end $g$;

-- 1. the two flags ----------------------------------------------------------------------------------------------------------------------------------------------------------------
alter table public.inventory_items add column if not exists is_optional boolean not null default false;
alter table public.inventory_items add column if not exists is_critical boolean not null default false;
do $c$
begin
  if not exists (select 1 from pg_constraint where conrelid = 'public.inventory_items'::regclass and conname = 'inventory_items_optional_not_critical') then
    alter table public.inventory_items add constraint inventory_items_optional_not_critical check (not (is_optional and is_critical));
  end if;
end $c$;
comment on column public.inventory_items.is_optional is 's136: never raises a low or out alert (staff_home_v1, notices_v1, the Restock task, the admin overview, the catalogue attention, supply reminders). Still in the Sunday count.';
comment on column public.inventory_items.is_critical is 's136: everyone is told the moment it goes from above 0 to 0 or less (trigger s_supply_critical_out). Never together with is_optional.';

-- 2. optional items never raise a low or out alert: the live bodies, pattern replaced ------------------------------------------------------------------------------------------------
-- want = the exact number of occurrences in the live body (read from the latest definition of each function across all migrations). A body that already holds the new text
-- want times is skipped; any other count stops the release (55000) and nothing changes.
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
    v_def := replace(pg_get_functiondef(to_regprocedure(r.sig)), chr(13), '');
    v_new := (length(v_def) - length(replace(v_def, r.new_txt, ''))) / length(r.new_txt);
    v_old := (length(v_def) - length(replace(v_def, r.old_txt, ''))) / length(r.old_txt);
    if v_new = r.want then
      raise notice 's136: % already carries change % (skipped)', r.sig, r.n;
      continue;
    end if;
    if v_new <> 0 or v_old <> r.want then
      raise exception using errcode = '55000', message = format('s136: %s change %s found the old text %s times and the new text %s times, expected %s and 0: re-cut it from the live body', r.sig, r.n, v_old, v_new, r.want);
    end if;
    execute replace(v_def, r.old_txt, r.new_txt);
    v_def := replace(pg_get_functiondef(to_regprocedure(r.sig)), chr(13), '');
    if (length(v_def) - length(replace(v_def, r.new_txt, ''))) / length(r.new_txt) <> r.want then
      raise exception using errcode = '55000', message = format('s136: %s change %s did not produce the expected body', r.sig, r.n);
    end if;
  end loop;
end $p$;

-- the weekly Restock task is recomputed when an item turns optional or back
drop trigger if exists s_inventory_low_task on public.inventory_items;
create trigger s_inventory_low_task
  after insert or update of qty_on_hand, reorder_below, is_active, is_optional on public.inventory_items
  for each statement execute function public.s_inventory_low_task_v1();

-- 3. tables -----------------------------------------------------------------------------------------------------------------------------------------------------------------------
create table if not exists public.supply_reminders (
  id uuid primary key default gen_random_uuid(),
  property_id uuid not null references public.properties(id),
  item_id uuid references public.inventory_items(id) on delete set null,
  kind text not null check (kind in ('staff', 'arrival', 'critical_out', 'daily_low', 'sunday_count', 'proposed_stale')),
  ref text check (ref is null or char_length(ref) between 1 and 200),
  sent_by uuid,
  note text check (note is null or (char_length(note) between 1 and 200 and note = btrim(note))),
  created_at timestamptz not null default now(),
  push_due_at timestamptz default now(),
  pushed_at timestamptz,
  push_status text check (push_status is null or char_length(push_status) between 1 and 40)
);
create index if not exists supply_reminders_item_idx on public.supply_reminders(item_id, kind, created_at desc);
create index if not exists supply_reminders_day_idx on public.supply_reminders(property_id, kind, created_at desc);
create index if not exists supply_reminders_due_idx on public.supply_reminders(push_due_at) where pushed_at is null and push_status is null;
create unique index if not exists supply_reminders_once_uq on public.supply_reminders(kind, ref, item_id) where kind in ('arrival', 'sunday_count');
create unique index if not exists supply_reminders_stale_uq on public.supply_reminders(kind, ref) where kind = 'proposed_stale';
alter table public.supply_reminders enable row level security;
revoke all on public.supply_reminders from public, anon, authenticated, service_role;
grant select, update on public.supply_reminders to service_role;
drop policy if exists supply_reminders_service_all on public.supply_reminders;
create policy supply_reminders_service_all on public.supply_reminders for all to service_role using (true) with check (true);
comment on table public.supply_reminders is
  's136: one row per item a supply reminder told about (proposed_stale: per shopping row). Written only by the s136 definer functions and the critical trigger; read and stamped (pushed_at, push_status) by notify-staff-supply as service_role.';

create table if not exists public.supply_low_state (
  item_id uuid primary key references public.inventory_items(id) on delete cascade,
  property_id uuid not null references public.properties(id),
  low_since timestamptz not null default now()
);
alter table public.supply_low_state enable row level security;
revoke all on public.supply_low_state from public, anon, authenticated, service_role;
comment on table public.supply_low_state is 's136: the items the 07:00 job already told as low. A row leaves when its item is no longer low, so the next drop is "newly low" again. Closed table.';

-- 4. internal helpers (granted to nobody) -------------------------------------------------------------------------------------------------------------------------------------------
-- 21:00 to 07:00 Manila is quiet: a push asked then waits for the next 07:00
create or replace function public.supply_push_due_v1(p_at timestamptz)
returns timestamptz language sql stable set search_path = '' as $$
  select case when x.l::time >= time '21:00' then ((x.l::date + 1) + time '07:00') at time zone 'Asia/Manila'
              when x.l::time < time '07:00' then (x.l::date + time '07:00') at time zone 'Asia/Manila'
              else p_at end
    from (select p_at at time zone 'Asia/Manila' as l) x;
$$;

-- "A", "A, B", "A, B, C", "A, B, C and 2 more"
create or replace function public.supply_names_v1(p_names text[])
returns text language sql immutable set search_path = '' as $$
  select case when coalesce(cardinality(p_names), 0) <= 3 then array_to_string(p_names, ', ')
              else array_to_string(p_names[1:3], ', ') || ' and ' || (cardinality(p_names) - 3)::text || ' more' end;
$$;

-- ask notify-staff-supply for these rows. Guarded and dynamic like ops_notices_push_trg: no pg_net or no vault secret (a rehearsal copy) = no push; only the Cascade house property.
-- Never raises. true = the request was queued.
create or replace function public.supply_push_v1(p_ids uuid[])
returns boolean language plpgsql volatile security definer set search_path = '' as $$
declare v_secret text; v_ids uuid[];
begin
  select array_agg(s.id order by s.created_at, s.id) into v_ids from public.supply_reminders s where s.id = any (coalesce(p_ids, '{}'::uuid[])) and s.pushed_at is null;
  if v_ids is null then return false; end if;
  begin
    if to_regnamespace('net') is null or to_regclass('vault.decrypted_secrets') is null
       or exists (select 1 from public.supply_reminders s where s.id = any (v_ids) and s.property_id <> '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd') then
      update public.supply_reminders set push_status = 'no_push' where id = any (v_ids);
      return false;
    end if;
    execute $q$select decrypted_secret from vault.decrypted_secrets where name = 'cascade_cron_shared_secret' limit 1$q$ into v_secret;
    if coalesce(v_secret, '') = '' then
      update public.supply_reminders set push_status = 'no_push' where id = any (v_ids);
      return false;
    end if;
    perform net.http_post(
      url := 'https://qkgfhsdppslwunarczeq.supabase.co/functions/v1/notify-staff-supply',
      headers := jsonb_build_object('Content-Type', 'application/json', 'x-cascade-cron-secret', v_secret),
      body := jsonb_build_object('reminder_ids', to_jsonb(v_ids)),
      timeout_milliseconds := 20000);
    update public.supply_reminders set push_status = 'queued' where id = any (v_ids) and push_status is null;
    return true;
  exception when others then
    raise warning 'supply_push_v1: could not queue the supply push (%)', sqlstate;
    return false;
  end;
end $$;

-- 5. inventory_item_flags_v1 ------------------------------------------------------------------------------------------------------------------------------------------------------
-- The manage_inventory gate of the catalogue edit (owner, admin). A missing item is judged on the caller's own first property, so "not_found" is never shown to someone who could not edit anything.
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

-- 6. supply_remind_v1 -------------------------------------------------------------------------------------------------------------------------------------------------------------
-- One call = one ref (the call id) on every row it writes, one Follow-ups task, one push. The 6-hour rule is per item and counts only kind staff.
-- The shopping-list row is the one the Running low button writes (stock/I_stock.js lowQty + shopAddCall): packs back to par, or to 2 x reorder level, at least 1.
create or replace function public.supply_remind_v1(p_property_id uuid, p_item_ids uuid[], p_note text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid(); v_now timestamptz := now(); v_due timestamptz; v_ref text := gen_random_uuid()::text;
  v_ids uuid[]; v_n integer; v_note text; v_last timestamptz; v_rid uuid; v_next timestamptz; v_target numeric;
  v_sent uuid[] := '{}'; v_rids uuid[] := '{}'; v_names text[] := '{}'; v_listed text[] := '{}'; v_skipped jsonb := '[]'::jsonb;
  v_by text; v_title text; v_detail text; v_push text;
  r record;
begin
  if v_uid is null or p_property_id is null or not coalesce(public.current_staff_authorized('read_operations', p_property_id), false) then
    return jsonb_build_object('ok', false, 'reason', 'not_authorized');
  end if;
  select array_agg(distinct x) into v_ids from unnest(coalesce(p_item_ids, '{}'::uuid[])) x where x is not null;
  v_n := coalesce(cardinality(v_ids), 0);
  if v_n < 1 or v_n > 10 or cardinality(p_item_ids) > 10
     or (select count(*) from public.inventory_items i where i.id = any (v_ids) and i.property_id = p_property_id and i.is_active) <> v_n then
    return jsonb_build_object('ok', false, 'reason', 'bad_items');
  end if;
  v_note := nullif(btrim(left(btrim(coalesce(p_note, '')), 200)), '');
  perform pg_advisory_xact_lock(hashtextextended('s136_supply_remind:' || p_property_id::text, 0)); -- two taps at once cannot both pass the 6-hour rule
  v_due := public.supply_push_due_v1(v_now);

  for r in select i.id, i.name, i.qty_on_hand, i.reorder_below, i.par_qty, i.units_per_purchase, i.purchase_unit
             from public.inventory_items i where i.id = any (v_ids) order by i.name, i.id loop
    select max(s.created_at) into v_last from public.supply_reminders s where s.item_id = r.id and s.kind = 'staff';
    if v_last is not null and v_last > v_now - interval '6 hours' then
      v_skipped := v_skipped || jsonb_build_array(jsonb_build_object('item_id', r.id, 'next_at', v_last + interval '6 hours'));
      v_next := least(coalesce(v_next, v_last + interval '6 hours'), v_last + interval '6 hours');
      continue;
    end if;
    insert into public.supply_reminders(property_id, item_id, kind, ref, sent_by, note, created_at, push_due_at)
    values (p_property_id, r.id, 'staff', v_ref, v_uid, v_note, v_now, v_due) returning id into v_rid;
    v_rids := v_rids || v_rid; v_sent := v_sent || r.id; v_names := v_names || r.name;
    if not exists (select 1 from public.inventory_shopping_list l where l.property_id = p_property_id and l.item_id = r.id and l.status in ('proposed', 'approved')) then
      v_target := coalesce(r.par_qty, r.reorder_below * 2);
      insert into public.inventory_shopping_list(property_id, item_id, item_name, quantity, purchase_unit, reason, proposed_by, idempotency_key)
      values (p_property_id, r.id, r.name,
              case when v_target is null or r.qty_on_hand is null then 1
                   else greatest(1, ceil(greatest(v_target - r.qty_on_hand, 0) / coalesce(nullif(r.units_per_purchase, 0), 1))) end,
              r.purchase_unit, 'Running low (from the staff app)', v_uid, 'supply-' || v_rid::text);
      v_listed := v_listed || r.name;
    end if;
  end loop;

  if cardinality(v_sent) = 0 then
    return jsonb_build_object('ok', false, 'reason', 'too_soon', 'next_at', v_next, 'skipped', v_skipped);
  end if;

  v_by := coalesce(public.s_inventory_actor_name_v1(v_uid), 'Staff');
  v_title := 'Supplies running low: ' || public.supply_names_v1(v_names);
  v_detail := 'Reminder from ' || v_by || ' in the Staff app.'
              || case when cardinality(v_listed) > 0 then E'\nAdded to the shopping list: ' || array_to_string(v_listed, ', ') || '.' else E'\nAlready on the shopping list.' end
              || coalesce(E'\nNote: ' || v_note, '');
  perform public.system_task_open_v1(p_property_id, 'supply_reminder', v_ref, left(public.staff_redact_v1(v_title), 200), public.staff_redact_v1(v_detail), 'normal');

  if v_due <= v_now then perform public.supply_push_v1(v_rids); v_push := 'now'; else v_push := 'deferred'; end if;
  return jsonb_build_object('ok', true, 'sent', to_jsonb(v_sent), 'skipped', v_skipped, 'push', v_push);
end $$;

-- 7. supply_reminders_today_v1 ----------------------------------------------------------------------------------------------------------------------------------------------------
-- level: out at 0 or less, low at or below the reorder level; any other item dropped out (restocked). The note is free text: staff_redact_v1, like every staff read (D-289).
create or replace function public.supply_reminders_today_v1(p_property_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null or p_property_id is null or not coalesce(public.current_staff_authorized('read_operations', p_property_id), false) then
    raise exception using errcode = '42501', message = 'forbidden';
  end if;
  return coalesce((
    select jsonb_agg(b.obj order by b.at desc, b.ref)
      from (select g.ref, g.at,
                   jsonb_build_object('at', g.at, 'by_name', coalesce(public.s_inventory_actor_name_v1(g.sent_by), 'Staff'), 'items', g.items,
                                      'note', public.staff_redact_v1(g.note)) obj
              from (select s.ref, min(s.created_at) at, (array_agg(s.sent_by))[1] sent_by, max(s.note) note,
                           jsonb_agg(jsonb_build_object('item_id', i.id, 'name', i.name, 'level', case when i.qty_on_hand <= 0 then 'out' else 'low' end) order by i.name, i.id) items
                      from public.supply_reminders s
                      join public.inventory_items i on i.id = s.item_id
                     where s.property_id = p_property_id and s.kind = 'staff'
                       and (s.created_at at time zone 'Asia/Manila')::date = public.manila_today()
                       and (i.qty_on_hand <= 0 or (i.reorder_below is not null and i.qty_on_hand <= i.reorder_below))
                     group by s.ref) g
             order by g.at desc, g.ref limit 20) b), '[]'::jsonb);
end $$;

-- 8. critical out --------------------------------------------------------------------------------------------------------------------------------------------------------------
create or replace function public.s_supply_critical_out_v1()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_id uuid; v_due timestamptz;
begin
  begin
    v_due := public.supply_push_due_v1(now());
    insert into public.supply_reminders(property_id, item_id, kind, push_due_at) values (new.property_id, new.id, 'critical_out', v_due) returning id into v_id;
    if v_due <= now() then perform public.supply_push_v1(array[v_id]); end if;
  exception when others then
    raise warning 's_supply_critical_out_v1: % (%)', sqlerrm, sqlstate;
  end;
  return null;
end $$;
drop trigger if exists s_supply_critical_out on public.inventory_items;
create trigger s_supply_critical_out
  after update of qty_on_hand on public.inventory_items
  for each row when (new.is_critical and new.is_active and old.qty_on_hand > 0 and new.qty_on_hand <= 0)
  execute function public.s_supply_critical_out_v1();

-- 9. the automatic reminders ----------------------------------------------------------------------------------------------------------------------------------------------------
-- p_on and p_property_id exist for tests and hand runs; the jobs call them with no arguments (today in Manila, every ACTIVE property).

-- 16:00 Manila: the day before a check-in, what is low for that stay. One set per stay (ref = the stay uid). Everyone.
create or replace function public.supply_arrival_v1(p_on date default null, p_property_id uuid default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  v_today date := coalesce(p_on, public.manila_today()); v_prop uuid; v_due timestamptz := public.supply_push_due_v1(now());
  v_ids uuid[]; v_stays integer := 0; v_rows integer := 0; v_ps integer; v_pr integer; e record;
begin
  for v_prop in select p.id from public.properties p where p.is_active and (p_property_id is null or p.id = p_property_id) order by p.id loop
    begin
      v_ps := 0; v_pr := 0;
      for e in select c.uid from public.calendar_events c
                where c.property_id = v_prop and c.status = 'confirmed' and c.checkin_date = v_today + 1 and c.uid is not null and char_length(c.uid) <= 200
                order by c.uid loop
        if exists (select 1 from public.supply_reminders s where s.property_id = v_prop and s.kind = 'arrival' and s.ref = e.uid) then continue; end if;
        with ins as (
          insert into public.supply_reminders(property_id, item_id, kind, ref, push_due_at)
          select v_prop, i.id, 'arrival', e.uid, v_due from public.inventory_items i
           where i.property_id = v_prop and i.is_active and not i.is_optional and i.reorder_below is not null and i.qty_on_hand <= i.reorder_below
           order by i.name, i.id
          on conflict do nothing returning id)
        select array_agg(id) into v_ids from ins;
        if v_ids is null then continue; end if;
        v_ps := v_ps + 1; v_pr := v_pr + cardinality(v_ids);
        if v_due <= now() then perform public.supply_push_v1(v_ids); end if;
      end loop;
      v_stays := v_stays + v_ps; v_rows := v_rows + v_pr;
    exception when others then
      raise warning 'supply_arrival_v1: property % skipped (sqlstate %)', v_prop, sqlstate;
    end;
  end loop;
  return jsonb_build_object('on', v_today, 'stays', v_stays, 'reminders', v_rows);
end $$;

-- 07:00 Manila: (a) the pushes deferred overnight, (b) daily_low, (c) proposed_stale. Owners and admins for (b) and (c).
create or replace function public.supply_daily_v1(p_on date default null, p_property_id uuid default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  v_today date := coalesce(p_on, public.manila_today()); v_prop uuid; v_due timestamptz := public.supply_push_due_v1(now());
  v_ids uuid[]; v_deferred integer := 0; v_low integer := 0; v_stale integer := 0; v_d integer; v_l integer; v_s integer;
begin
  for v_prop in select p.id from public.properties p where p.is_active and (p_property_id is null or p.id = p_property_id) order by p.id loop
    begin
      v_d := 0; v_l := 0; v_s := 0;
      -- (a) a reminder written in quiet hours, not asked yet (the edge function sends each group of rows as one push)
      select array_agg(s.id order by s.created_at, s.id) into v_ids from public.supply_reminders s
       where s.property_id = v_prop and s.pushed_at is null and s.push_status is null
         and s.push_due_at > s.created_at and s.push_due_at <= now() and s.push_due_at > now() - interval '1 day';
      if v_ids is not null then v_d := cardinality(v_ids); perform public.supply_push_v1(v_ids); end if;

      -- (b) newly low: low now and not told yet; an item no longer low (or optional, or inactive) leaves supply_low_state
      delete from public.supply_low_state st
       where st.property_id = v_prop
         and not exists (select 1 from public.inventory_items i where i.id = st.item_id
                            and i.is_active and not i.is_optional and i.reorder_below is not null and i.qty_on_hand <= i.reorder_below);
      with low as (
        select i.id, i.name from public.inventory_items i
         where i.property_id = v_prop and i.is_active and not i.is_optional and i.reorder_below is not null and i.qty_on_hand <= i.reorder_below
           and not exists (select 1 from public.supply_low_state st where st.item_id = i.id)),
      st as (insert into public.supply_low_state(item_id, property_id) select low.id, v_prop from low on conflict (item_id) do nothing returning item_id),
      ins as (insert into public.supply_reminders(property_id, item_id, kind, ref, push_due_at)
              select v_prop, low.id, 'daily_low', v_today::text, v_due from low join st on st.item_id = low.id order by low.name, low.id returning id)
      select array_agg(id) into v_ids from ins;
      if v_ids is not null then v_l := cardinality(v_ids); if v_due <= now() then perform public.supply_push_v1(v_ids); end if; end if;

      -- (c) shopping rows still proposed after 48 hours, once per row
      with ins as (
        insert into public.supply_reminders(property_id, item_id, kind, ref, push_due_at)
        select v_prop, l.item_id, 'proposed_stale', l.id::text, v_due from public.inventory_shopping_list l
         where l.property_id = v_prop and l.status = 'proposed' and l.proposed_at < now() - interval '48 hours'
           and not exists (select 1 from public.supply_reminders s where s.kind = 'proposed_stale' and s.ref = l.id::text)
         order by l.proposed_at, l.id
        on conflict do nothing returning id)
      select array_agg(id) into v_ids from ins;
      if v_ids is not null then v_s := cardinality(v_ids); if v_due <= now() then perform public.supply_push_v1(v_ids); end if; end if;
      v_deferred := v_deferred + v_d; v_low := v_low + v_l; v_stale := v_stale + v_s;
    exception when others then
      raise warning 'supply_daily_v1: property % skipped (sqlstate %)', v_prop, sqlstate;
    end;
  end loop;
  return jsonb_build_object('on', v_today, 'deferred', v_deferred, 'daily_low', v_low, 'proposed_stale', v_stale);
end $$;

-- Sunday 17:00 Manila: active items (optional included) not counted in 7 days, once per item per ISO week (ref). Everyone.
-- Counted = the catalogue's countedAt: a reconcile movement (Count it in the app) or a Telegram count audit row.
create or replace function public.supply_sunday_v1(p_on date default null, p_property_id uuid default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  v_today date := coalesce(p_on, public.manila_today()); v_week text := to_char(coalesce(p_on, public.manila_today()), 'IYYY-"W"IW');
  v_prop uuid; v_due timestamptz := public.supply_push_due_v1(now()); v_ids uuid[]; v_rows integer := 0;
begin
  for v_prop in select p.id from public.properties p where p.is_active and (p_property_id is null or p.id = p_property_id) order by p.id loop
    begin
      with ins as (
        insert into public.supply_reminders(property_id, item_id, kind, ref, push_due_at)
        select v_prop, i.id, 'sunday_count', v_week, v_due from public.inventory_items i
         where i.property_id = v_prop and i.is_active
           and coalesce(greatest(
                 (select max(m.created_at) from public.inventory_stock_movements m where m.item_id = i.id and m.kind = 'reconcile'),
                 (select max(a.created_at) from public.inventory_audit_log a where a.entity_type = 'inventory_items' and a.entity_id = i.id and a.action = 'telegram_count')),
               '-infinity'::timestamptz) < now() - interval '7 days'
           and not exists (select 1 from public.supply_reminders s where s.kind = 'sunday_count' and s.ref = v_week and s.item_id = i.id)
         order by i.name, i.id
        on conflict do nothing returning id)
      select array_agg(id) into v_ids from ins;
      if v_ids is not null then v_rows := v_rows + cardinality(v_ids); if v_due <= now() then perform public.supply_push_v1(v_ids); end if; end if;
    exception when others then
      raise warning 'supply_sunday_v1: property % skipped (sqlstate %)', v_prop, sqlstate;
    end;
  end loop;
  return jsonb_build_object('on', v_today, 'week', v_week, 'reminders', v_rows);
end $$;

-- Times are Manila, cron is UTC. Where pg_cron is absent (a rehearsal copy) nothing is scheduled.
do $cron$
declare r record;
begin
  if to_regclass('cron.job') is null then
    raise notice 'pg_cron absent (rehearsal copy) - the s136 supply jobs are not scheduled';
    return;
  end if;
  for r in select * from (values ('supply-arrival-1600', '0 8 * * *', 'select public.supply_arrival_v1()'),
                                  ('supply-daily-0700', '0 23 * * *', 'select public.supply_daily_v1()'),
                                  ('supply-sunday-1700', '0 9 * * 0', 'select public.supply_sunday_v1()')) t(name, cron, cmd) loop
    if exists (select 1 from cron.job where jobname = r.name) then perform cron.unschedule(r.name); end if;
    perform cron.schedule(r.name, r.cron, r.cmd);
  end loop;
end $cron$;

-- 10. grants (ML-21) -------------------------------------------------------------------------------------------------------------------------------------------------------------
revoke all on function public.supply_push_due_v1(timestamptz) from public, anon, authenticated, service_role;
revoke all on function public.supply_names_v1(text[]) from public, anon, authenticated, service_role;
revoke all on function public.supply_push_v1(uuid[]) from public, anon, authenticated, service_role;
revoke all on function public.s_supply_critical_out_v1() from public, anon, authenticated, service_role;
revoke all on function public.supply_arrival_v1(date, uuid) from public, anon, authenticated, service_role;
revoke all on function public.supply_daily_v1(date, uuid) from public, anon, authenticated, service_role;
revoke all on function public.supply_sunday_v1(date, uuid) from public, anon, authenticated, service_role;
revoke all on function public.inventory_item_flags_v1(uuid, boolean, boolean) from public, anon, service_role;
revoke all on function public.supply_remind_v1(uuid, uuid[], text) from public, anon, service_role;
revoke all on function public.supply_reminders_today_v1(uuid) from public, anon, service_role;
grant execute on function public.inventory_item_flags_v1(uuid, boolean, boolean) to authenticated;
grant execute on function public.supply_remind_v1(uuid, uuid[], text) to authenticated;
grant execute on function public.supply_reminders_today_v1(uuid) to authenticated;
-- the patched functions keep their grants (create or replace keeps the ACL); restated as the migrations that made them left them
revoke all on function public.staff_home_v1(uuid) from public, anon;
grant execute on function public.staff_home_v1(uuid) to authenticated, service_role;
revoke all on function public.notices_v1(uuid) from public, anon;
grant execute on function public.notices_v1(uuid) to authenticated, service_role;
revoke all on function public.s_inventory_low_task_v1() from public, anon, authenticated, service_role;
revoke all on function public.system_tasks_expire_v1(timestamp with time zone) from public, anon, authenticated;
grant execute on function public.system_tasks_expire_v1(timestamp with time zone) to service_role;

comment on function public.inventory_item_flags_v1(uuid, boolean, boolean) is 's136: manage_inventory (owner, admin). Sets Optional / Critical (null = leave as is). {ok:true, item_id, optional, critical} or {ok:false, reason: not_authorized | not_found | optional_and_critical}.';
comment on function public.supply_remind_v1(uuid, uuid[], text) is 's136: read_operations. 1 to 10 active items, each once per 6 hours: {ok:true, sent, skipped:[{item_id,next_at}], push: now|deferred} or {ok:false, reason: not_authorized | bad_items | too_soon (next_at, skipped)}. Shopping list (proposed), one Follow-ups task, one push to owners and admins.';
comment on function public.supply_reminders_today_v1(uuid) is 's136: read_operations, else 42501. Today''s (Manila) staff supply reminders, newest first: [{at, by_name, items:[{item_id, name, level: low|out}], note}]; restocked items drop out.';
comment on function public.supply_daily_v1(date, uuid) is 's136: internal, pg_cron supply-daily-0700. Deferred pushes, daily_low (newly low, supply_low_state), proposed_stale (proposed for 48 hours, once per row).';
comment on function public.supply_arrival_v1(date, uuid) is 's136: internal, pg_cron supply-arrival-1600. The day before a check-in: the items low now, one set per stay.';
comment on function public.supply_sunday_v1(date, uuid) is 's136: internal, pg_cron supply-sunday-1700. Active items, optional included, not counted in 7 days; once per item per ISO week.';

-- forward check --------------------------------------------------------------------------------------------------------------------------------------------------------------
do $f$
begin
  if not (select relrowsecurity from pg_class where oid = 'public.supply_reminders'::regclass) or not (select relrowsecurity from pg_class where oid = 'public.supply_low_state'::regclass) then
    raise exception 's136: RLS is not on for the supply tables'; end if;
  if has_table_privilege('anon', 'public.supply_reminders', 'select') or has_table_privilege('authenticated', 'public.supply_reminders', 'select')
     or has_table_privilege('authenticated', 'public.supply_low_state', 'select') then raise exception 's136: an API role can read a supply table'; end if;
  if has_function_privilege('authenticated', 'public.supply_push_v1(uuid[])', 'execute') or has_function_privilege('service_role', 'public.supply_daily_v1(date,uuid)', 'execute') then
    raise exception 's136: an API role can run an internal supply function'; end if;
  if position('not i.is_optional' in pg_get_functiondef('public.notices_v1(uuid)'::regprocedure)) = 0
     or position('''optional'', i.is_optional' in pg_get_functiondef('public.get_inventory_catalogue_v1(uuid)'::regprocedure)) = 0 then
    raise exception 's136: a low-stock reader was not patched'; end if;
end $f$;

commit;
