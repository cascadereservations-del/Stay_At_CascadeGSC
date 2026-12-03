-- Rollback of 20261230000000_quirks.sql (Lloyd 2026-12-03, D-463). Restores exactly the one function body the release replaced and drops exactly what it added (ML-77):
-- s_cf_waiting_v1 (body below = the live body read 2026-12-03, md5 of prosrc with CR stripped 329da92b282f0ba14ff2075b8c2ebc0f), concierge_no_reply_v1, staff_verifier_findings_v1,
-- staff_site_funnel_v1, staff_app_facts_v1 and the concierge_threads.no_reply_at column. concierge_conversations_v1, concierge_waiting_v1 and notices_v1 were never replaced.
-- Data note: no_reply_at is dropped with its column. Hand-offs already closed by "No reply needed" (status dismissed, resolved_by 'staff app (no reply needed)') stay closed, and the admin_audit_log rows stay.
-- Order: restore the function first (the new body reads no_reply_at), then drop the functions, then the column. Roll Staff back to 3.4.79 first or leave it: it fails soft when a function is missing.
begin;

create or replace function public.s_cf_waiting_v1()
returns table (psid text, needs_reply boolean, waiting_since timestamptz)
language sql
stable
set search_path to ''
as $fn$
  select t.psid, x.needs_reply,
         case when not x.needs_reply then null
              when oh.n > 0 then oh.oldest
              else coalesce((select max(public.s_cf_ts_v1(e ->> 'at')) from jsonb_array_elements(t.history) e where e ->> 'role' = 'guest'), t.updated_at)
         end
    from public.concierge_threads t
    cross join lateral (select count(*)::int as n, min(h.created_at) as oldest
                          from public.concierge_handoffs h where h.psid = t.psid and h.status = 'open') oh
    cross join lateral (select coalesce(oh.n > 0 or (t.human_until > now() and (t.history -> -1) ->> 'role' = 'guest'), false) as needs_reply) x
   where jsonb_typeof(t.history) = 'array';
$fn$;
revoke all on function public.s_cf_waiting_v1() from public, anon, authenticated, service_role;

drop function if exists public.concierge_no_reply_v1(text, timestamptz);
drop function if exists public.concierge_no_reply_v1(text);   -- the one-argument form too, in case an earlier draft ran
drop function if exists public.staff_app_facts_v1();
drop function if exists public.staff_verifier_findings_v1();
drop function if exists public.staff_site_funnel_v1(integer);
alter table public.concierge_threads drop column if exists no_reply_at;

do $$
begin
  if exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'concierge_threads' and column_name = 'no_reply_at')
     or to_regprocedure('public.concierge_no_reply_v1(text, timestamptz)') is not null or to_regprocedure('public.concierge_no_reply_v1(text)') is not null or to_regprocedure('public.staff_app_facts_v1()') is not null or to_regprocedure('public.staff_verifier_findings_v1()') is not null or to_regprocedure('public.staff_site_funnel_v1(integer)') is not null then
    raise exception 'quirks rollback: something this release added is still there' using errcode = '55000'; end if;
  if (select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = to_regprocedure('public.s_cf_waiting_v1()')) <> '329da92b282f0ba14ff2075b8c2ebc0f' then
    raise exception 'quirks rollback: s_cf_waiting_v1 is not the restored live body' using errcode = '55000'; end if;
  perform 1 from public.s_cf_waiting_v1();
end $$;

commit;
