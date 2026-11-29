-- Rollback of 20261215000000_cassy_lessons.sql. Order: take the callers down first (messenger-concierge capture and flags, daily-digest's new keys, the Staff
-- lessons screen); the old messenger-concierge and daily-digest work against the restored schema.
-- Puts cassy_week_v1 and guest_retention_nightly_v1 back byte for byte, drops the new functions, the cassy_learning switch and concierge_turn_stats.flags
-- (the recorded flags are lost). Lessons: rows never taught, or whose teach was undone, are deleted (they were disposable, and the restored nightly job would no
-- longer delete them). The table is dropped when nothing is left; otherwise the live taught rows are KEPT (they hold the row each fact replaced) with no API read for signed-in users.
-- house_facts is not touched: retire or restore taught facts BEFORE rolling back if they must go.
begin;

do $guard$
begin
  if to_regprocedure('public.cassy_lesson_capture_v1(text,text,text,text,text[])') is null then
    raise exception 'rollback 20261215: cassy lessons is not applied' using errcode = '55000';
  end if;
end $guard$;

drop function if exists public.cassy_lesson_capture_v1(text, text, text, text, text[]);
drop function if exists public.cassy_lessons_list();
drop function if exists public.cassy_lesson_decide(uuid, text, text, text, text, text, text[]);
drop function if exists public.cassy_learning_set(boolean);
drop function if exists public.s_cassy_text_blocked_v1(text, boolean);

create or replace function public.cassy_week_v1(p_since timestamptz)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'turns',  (select count(*) from concierge_turn_stats where at >= p_since and not probe),
    'linted', (select count(*) from concierge_turn_stats where at >= p_since and not probe and cardinality(lint) > 0),
    'rules',  coalesce((select jsonb_agg(jsonb_build_object('rule', r, 'n', n) order by n desc, r)
                from (select r, count(*) n from concierge_turn_stats, unnest(lint) r
                      where at >= p_since and not probe group by r order by n desc, r limit 2) x), '[]'::jsonb),
    'misses', (select count(*) from concierge_turn_stats where at >= p_since and not probe and house = 'miss'),
    'teach',  coalesce((select jsonb_agg(jsonb_build_object('words', miss, 'n', n) order by n desc, miss)
                from (select miss, count(*) n from concierge_turn_stats
                      where at >= p_since and not probe and house = 'miss' and coalesce(miss, '') <> ''
                      group by miss order by n desc, miss limit 3) x), '[]'::jsonb)
  );
$$;
revoke all on function public.cassy_week_v1(timestamptz) from public, anon, authenticated;
grant execute on function public.cassy_week_v1(timestamptz) to service_role;

create or replace function public.guest_retention_nightly_v1()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare v_n integer;
begin
  perform public.record_job_heartbeat('guest-retention-nightly', 'started');
  begin
    v_n := public.purge_guest_topics_v1();
  exception when others then
    perform public.record_job_heartbeat('guest-retention-nightly', 'failed', 'TOPIC_PURGE_FAILED');
    return -1;
  end;
  perform public.record_job_heartbeat('guest-retention-nightly', 'succeeded');
  return v_n;
end;
$$;
revoke all on function public.guest_retention_nightly_v1() from public, anon, authenticated, service_role;
comment on function public.guest_retention_nightly_v1() is 'S96: nightly (pg_cron guest-retention-nightly) purge with started / succeeded / failed heartbeats; returns rows purged, or -1 after a failure.';

alter table public.concierge_turn_stats drop column if exists flags;
delete from public.app_settings where key = 'cassy_learning';

do $lessons$
declare v_kept integer;
begin
  if to_regclass('public.cassy_lessons') is null then return; end if;
  lock table public.cassy_lessons in access exclusive mode;
  delete from public.cassy_lessons where not (status = 'taught' and restored_at is null);
  select count(*) into v_kept from public.cassy_lessons;
  if v_kept = 0 then
    drop table public.cassy_lessons;
    raise notice 'rollback 20261215: cassy_lessons dropped (nothing taught)';
  else
    raise notice 'rollback 20261215: cassy_lessons KEPT, % taught row(s)', v_kept;
  end if;
end $lessons$;

commit;
