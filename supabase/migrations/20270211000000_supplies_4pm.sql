-- 20270211000000_supplies_4pm.sql
-- Lloyd, 2026-12-27: the supplies reminder comes only at 4:00 pm Manila. The 7:00 am low-stock push and the Sunday 5:00 pm count push stop.
--   supply-daily-0700   keeps only the pushes that were written in quiet hours (a staff reminder at night must still arrive in the morning).
--   supply-daily-1600   new: supply_daily_v1 as it is (newly low, still to buy), beside supply-arrival-1600.
--   supply-sunday-1700  switched off, not deleted.
-- supply_daily_v1 and supply_sunday_v1 do not change. No table, row or grant that exists changes.
-- Rollback: supabase/rollbacks/20270211_supplies_4pm.sql. Test: supabase/tests/database/supplies_4pm.sql.
-- No begin/commit: the apply runner wraps this file with its ledger row. pg_cron is absent from plain rehearsal copies: the job part is skipped there.

create or replace function public.supply_deferred_v1()
returns integer language plpgsql volatile security definer set search_path = '' as $$
declare v_prop uuid; v_ids uuid[]; v_n integer := 0;
begin
  for v_prop in select p.id from public.properties p where p.is_active order by p.id loop
    begin
      -- the same rows as part (a) of supply_daily_v1: written in quiet hours, due now, not asked yet, at most a day old
      select array_agg(s.id order by s.created_at, s.id) into v_ids from public.supply_reminders s
       where s.property_id = v_prop and s.pushed_at is null and s.push_status is null
         and s.push_due_at > s.created_at and s.push_due_at <= now() and s.push_due_at > now() - interval '1 day';
      if v_ids is not null then perform public.supply_push_v1(v_ids); v_n := v_n + cardinality(v_ids); end if;
    exception when others then
      raise warning 'supply_deferred_v1: property % skipped (sqlstate %)', v_prop, sqlstate;
    end;
  end loop;
  return v_n;
end $$;
revoke all on function public.supply_deferred_v1() from public, anon, authenticated, service_role;
comment on function public.supply_deferred_v1() is 'supplies_4pm: internal, pg_cron supply-daily-0700. Sends the supply pushes that were written in quiet hours; nothing else.';

do $cron$
declare v_id bigint; v_cmd text;
begin
  if to_regclass('cron.job') is null then
    raise notice 'pg_cron absent (rehearsal copy) - the supply jobs are not changed';
    return;
  end if;
  select jobid, command into v_id, v_cmd from cron.job where jobname = 'supply-daily-0700';
  if v_id is null or v_cmd not in ('select public.supply_daily_v1()', 'select public.supply_deferred_v1()') then
    raise exception 'supply-daily-0700 is not the reviewed job - read cron.job first' using errcode = '55000';
  end if;
  perform cron.alter_job(v_id, command := 'select public.supply_deferred_v1()');
  perform cron.schedule('supply-daily-1600', '0 8 * * *', 'select public.supply_daily_v1()');
  select jobid into v_id from cron.job where jobname = 'supply-sunday-1700';
  if v_id is null then raise exception 'supply-sunday-1700 is missing - read cron.job first' using errcode = '55000'; end if;
  perform cron.alter_job(v_id, active := false);
end $cron$;
