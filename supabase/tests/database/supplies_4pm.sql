-- supplies_4pm: release supplies_4pm_20270211. The 7:00 am job sends only what was written in quiet hours. Everything rolls back.
begin;
select plan(8);
create temp table asked(ids uuid[]) on commit drop;
grant all on asked to public;
create or replace function public.supply_push_v1(p_ids uuid[]) returns boolean language plpgsql security definer set search_path = '' as $$ begin insert into pg_temp.asked values (p_ids); return true; end $$;

select has_function('public', 'supply_deferred_v1', array[]::text[], 'the morning function exists');
select ok(not has_function_privilege('anon', 'public.supply_deferred_v1()', 'execute') and not has_function_privilege('authenticated', 'public.supply_deferred_v1()', 'execute')
  and not has_function_privilege('service_role', 'public.supply_deferred_v1()', 'execute'), 'no client can run it');

insert into public.properties(id, name, is_active) values ('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Cascade Hideaway', true) on conflict (id) do nothing;
update public.supply_reminders set push_status = 'test' where pushed_at is null and push_status is null;
create temp table r on commit drop as
  with p as (select id from public.properties where is_active order by id limit 1),
  x(ref, made, due) as (values ('night', now() - interval '8 hours', now() - interval '1 minute'), ('later', now() - interval '1 hour', now() + interval '1 hour'),
    ('day', now() - interval '1 hour', now() - interval '1 hour'), ('old', now() - interval '3 days', now() - interval '2 days')),
  i as (insert into public.supply_reminders(property_id, item_id, kind, ref, created_at, push_due_at)
        select p.id, null, 'proposed_stale', 'pgtap-' || x.ref, x.made, x.due from p, x returning id, ref) select * from i;
select is(public.supply_deferred_v1(), 1, 'one waiting push is sent');
select is((select array_agg(u) from asked, unnest(ids) u), (select array_agg(id) from r where ref = 'pgtap-night'), 'it is the one written in quiet hours; not due, daytime and old rows stay');
select is((select count(*) from public.supply_reminders where kind in ('daily_low', 'sunday_count') and created_at = now()), 0::bigint, 'the morning run writes no low-stock or count reminder');

create function pg_temp.jobs() returns setof text language plpgsql as $t$ begin
  if to_regclass('cron.job') is null then return query select * from skip(3, 'pg_cron is absent from the rehearsal copy'); return; end if;
  return query select is((select command || '|' || schedule from cron.job where jobname = 'supply-daily-0700' and active), 'select public.supply_deferred_v1()|0 23 * * *', '7:00 am: waiting pushes only');
  return query select is((select command || '|' || schedule from cron.job where jobname = 'supply-daily-1600' and active), 'select public.supply_daily_v1()|0 8 * * *', '4:00 pm: low stock and still to buy');
  return query select is((select active from cron.job where jobname = 'supply-sunday-1700'), false, 'the Sunday count push is off');
end $t$;
select * from pg_temp.jobs();
select * from finish();
rollback;
