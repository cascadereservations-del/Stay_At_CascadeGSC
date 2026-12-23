-- missing_report_nudge (Dec 23 2026, owner's words: "Staff should be notified on the app and gently nudge to send the reports").
-- A turnover check-out with no cleaning report gets three gentle signs until the report is saved, then they clear by themselves:
--   1. s_missing_reports_v1(p_now): the one list. A confirmed stay that checked out in the last 7 Manila days with no turnover report (the same match as
--      get_missed_cleanings: a report naming that check-out, or a report with no check-out filed that day or the next; a mid-stay clean never counts; the
--      same guest checking in again that day needs no clean). Today's check-out joins the list from 4:00 pm Manila (noon check-out, the clean window to
--      2:00 pm, two hours of leeway). Dates only, no guest names (D-289 spirit). No client grant.
--   2. staff_reports_missing_v1(): the Staff app's read for the Today card (cleaner) and the Needs you row (owner, admin, finance). Same gate as the pay reads.
--   3. staff_missing_report_nudges + _due_v1 / _claim_v1 / _release_v1 / _sent_v1: the phone alert, sent by the hourly release-expired-holds drain to every
--      active cleaner of the house. Two stages per check-out: 1 from 4:00 pm on the check-out day, 2 from 8:00 am the next day (the first hour out of quiet hours, so the next morning is one push); one push per cleaner per run,
--      however many dates; 8:00 am to 7:59 pm Manila only (same quiet hours as staff_report_reminders_due_v1). After stage 2 only the card stays.
--      Claim before send, an unsent claim older than an hour is taken over (A1), exactly as staff_report_reminders.
-- New objects only: nothing existing changes. Rollback: supabase/rollbacks/20270201_missing_report_nudge.sql.

create or replace function public.s_missing_reports_v1(p_now timestamptz default now())
returns table(checkout_date date, checkin_date date, days_late integer)
language sql stable security definer set search_path = '' as $$
  with k as (select (p_now at time zone 'Asia/Manila')::date as today, '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'::uuid as prop)
  select distinct on (ce.checkout_date) ce.checkout_date, ce.checkin_date, (k.today - ce.checkout_date)::integer
    from k join public.calendar_events ce on ce.property_id = k.prop
   where ce.status = 'confirmed'
     and ce.checkout_date between k.today - 7 and k.today
     and p_now >= ((ce.checkout_date + time '16:00') at time zone 'Asia/Manila')
     and not exists (
       select 1 from public.cleaning_sessions cs
        where cs.property_id = k.prop
          and coalesce(cs.cleaning_type, 'checkout') <> 'mid_stay'
          and (cs.checkout_date = ce.checkout_date
               or (cs.checkout_date is null and (cs.cleaned_at at time zone 'Asia/Manila')::date between ce.checkout_date and ce.checkout_date + 1)))
     and not exists (
       select 1 from public.calendar_events nx
        where nx.property_id = ce.property_id and nx.status = 'confirmed' and nx.checkin_date = ce.checkout_date and nx.id <> ce.id
          and public.stay_same_guest_v1(ce.id, nx.id))
   order by ce.checkout_date, ce.checkin_date;
$$;
comment on function public.s_missing_reports_v1(timestamptz) is
  'missing_report_nudge: confirmed check-outs of the last 7 Manila days with no turnover report (today''s from 4:00 pm Manila). Dates only. No client grant.';

create or replace function public.staff_reports_missing_v1()
returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare c_prop constant uuid := '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
begin
  if auth.uid() is null or not (public.current_staff_authorized('submit_cleaning', c_prop) or public.current_staff_authorized('read_finance', c_prop)) then
    return jsonb_build_object('ok', false, 'reason', 'not_authorized');
  end if;
  return jsonb_build_object('ok', true, 'missing', coalesce((
    select jsonb_agg(jsonb_build_object('checkout_date', m.checkout_date, 'checkin_date', m.checkin_date, 'days_late', m.days_late) order by m.checkout_date)
      from public.s_missing_reports_v1(now()) m), '[]'::jsonb));
end $$;
comment on function public.staff_reports_missing_v1() is
  'missing_report_nudge: the Staff app''s list of check-outs still without a cleaning report (Today card, Needs you row). Owner, admin, inspector, cleaner, finance.';

create table if not exists public.staff_missing_report_nudges (
  checkout_date date not null,
  stage smallint not null check (stage in (1, 2)),
  user_id uuid not null,
  claimed_at timestamptz not null default now(),
  sent_at timestamptz,
  primary key (checkout_date, stage, user_id)
);
alter table public.staff_missing_report_nudges enable row level security;
revoke all on table public.staff_missing_report_nudges from public, anon, authenticated, service_role;
grant select, insert, update, delete on table public.staff_missing_report_nudges to service_role;
comment on table public.staff_missing_report_nudges is
  'missing_report_nudge: one row per (check-out, stage 1|2, cleaner) claimed before a "the cleaning report is not sent yet" push; sent_at after the push. RLS on, no policy: service_role only.';

create or replace function public.staff_missing_report_nudges_due_v1(p_now timestamptz default now())
returns table(checkout_date date, stage smallint, user_id uuid, owed_dates date[])
language sql stable security definer set search_path = '' as $$
  with m as (select * from public.s_missing_reports_v1(p_now)),
  who as (
    select p.user_id from public.staff_access_profiles p
     where p.role = 'cleaner' and p.disabled_at is null
       and exists (select 1 from public.staff_property_access s where s.user_id = p.user_id and s.property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd')),
  st as (
    select m.checkout_date d,
           (case when p_now >= ((m.checkout_date + 1 + time '08:00') at time zone 'Asia/Manila') then 2 else 1 end)::smallint as stg
      from m)
  select st.d, st.stg, w.user_id, (select array_agg(m2.checkout_date order by m2.checkout_date) from m m2)
    from st cross join who w
   where extract(hour from p_now at time zone 'Asia/Manila') between 8 and 19
     and not exists (select 1 from public.staff_missing_report_nudges x
                      where x.checkout_date = st.d and x.user_id = w.user_id and x.stage >= st.stg
                        and not (x.sent_at is null and x.claimed_at < p_now - interval '1 hour'))
   order by w.user_id, st.d;
$$;
comment on function public.staff_missing_report_nudges_due_v1(timestamptz) is
  'missing_report_nudge: the pushes due now, one row per (check-out, stage, cleaner). A check-out already nudged at that stage (or a later one) is left out. service_role only.';

create or replace function public.staff_missing_report_nudge_claim_v1(p_checkout_date date, p_stage smallint, p_user_id uuid)
returns boolean
language sql volatile security definer set search_path = '' as $$
  with i as (
    insert into public.staff_missing_report_nudges(checkout_date, stage, user_id) values (p_checkout_date, p_stage, p_user_id)
    on conflict (checkout_date, stage, user_id) do update set claimed_at = now()
      where public.staff_missing_report_nudges.sent_at is null and public.staff_missing_report_nudges.claimed_at < now() - interval '1 hour'
    returning 1)
  select exists (select 1 from i);
$$;
create or replace function public.staff_missing_report_nudge_release_v1(p_checkout_date date, p_stage smallint, p_user_id uuid)
returns void
language sql volatile security definer set search_path = '' as $$
  -- a push that failed: the claim is made stale (not deleted, so the expand-phase release check passes), and the next run takes it again (due_v1 and claim_v1 treat
  -- an unsent claim older than an hour as free)
  update public.staff_missing_report_nudges set claimed_at = '-infinity' where checkout_date = p_checkout_date and stage = p_stage and user_id = p_user_id and sent_at is null;
$$;
create or replace function public.staff_missing_report_nudge_sent_v1(p_checkout_date date, p_stage smallint, p_user_id uuid)
returns void
language sql volatile security definer set search_path = '' as $$
  update public.staff_missing_report_nudges set sent_at = now() where checkout_date = p_checkout_date and stage = p_stage and user_id = p_user_id and sent_at is null;
$$;

-- grants: state the end state (ML-21)
revoke all on function public.s_missing_reports_v1(timestamptz) from public, anon, authenticated, service_role;
revoke all on function public.staff_reports_missing_v1() from public, anon, authenticated, service_role;
grant execute on function public.staff_reports_missing_v1() to authenticated;
revoke all on function public.staff_missing_report_nudges_due_v1(timestamptz) from public, anon, authenticated, service_role;
grant execute on function public.staff_missing_report_nudges_due_v1(timestamptz) to service_role;
revoke all on function public.staff_missing_report_nudge_claim_v1(date, smallint, uuid) from public, anon, authenticated, service_role;
grant execute on function public.staff_missing_report_nudge_claim_v1(date, smallint, uuid) to service_role;
revoke all on function public.staff_missing_report_nudge_release_v1(date, smallint, uuid) from public, anon, authenticated, service_role;
grant execute on function public.staff_missing_report_nudge_release_v1(date, smallint, uuid) to service_role;
revoke all on function public.staff_missing_report_nudge_sent_v1(date, smallint, uuid) from public, anon, authenticated, service_role;
grant execute on function public.staff_missing_report_nudge_sent_v1(date, smallint, uuid) to service_role;

