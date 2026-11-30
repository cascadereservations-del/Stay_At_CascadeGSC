-- Rollback of 20261220000000_cassy_inbox.sql. Take the callers down first: staff-inbox-recent, guest-reply-draft (limited path), airbnb-email-sync (message store),
-- messenger-concierge / host-reply (last_host_at) and the Staff inbox and Templates screens. Ship their previous builds, or accept their calls failing until this runs.
-- DATA LOSS: drops airbnb_guest_messages (masked Airbnb guest text), cassy_draft_log and reply_templates (including every template the owner edited or added) and the
-- concierge_threads.last_host_at column. Take the restore point named in the release file first; there is no other copy of edited templates.
-- Restores two function bodies exactly as they were before this release: staff_access_allowed (20261112000000, the cleaner loses read_guest_inbox_limited) and
-- guest_retention_nightly_v1 (20261215000000, no purge of the two dropped tables).
begin;

drop function if exists public.archive_reply_template_v1(uuid, integer);
drop function if exists public.save_reply_template_v1(uuid, uuid, text, text, text, text, text, integer, integer);
drop function if exists public.list_reply_templates_v1(uuid, text);
drop function if exists public.s_reply_template_unknown_placeholder_v1(text);
drop function if exists public.s_reply_template_secret_kind_v1(text);
drop function if exists public.log_cassy_draft_v1(text, text, text, text, boolean, integer);
drop function if exists public.s_inbox_recent_raw_v1(uuid);
drop function if exists public.airbnb_guest_message_store_v1(uuid, uuid, text, timestamptz, text);

-- the nightly job first (it names the two tables), then the tables
create or replace function public.guest_retention_nightly_v1()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare v_n integer := 0; v_lessons integer; v_error text;
begin
  perform public.record_job_heartbeat('guest-retention-nightly', 'started');
  begin
    v_n := public.purge_guest_topics_v1();
  exception when others then
    v_error := 'TOPIC_PURGE_FAILED';
  end;
  begin
    delete from public.cassy_lessons where created_at < now() - interval '180 days' and not (status = 'taught' and restored_at is null);
    get diagnostics v_lessons = row_count;
  exception when others then
    v_error := coalesce(v_error, 'LESSON_PURGE_FAILED');
  end;
  if v_error is not null then
    perform public.record_job_heartbeat('guest-retention-nightly', 'failed', v_error);
    return -1;
  end if;
  perform public.record_job_heartbeat('guest-retention-nightly', 'succeeded');
  return v_n + v_lessons;
end;
$$;
revoke all on function public.guest_retention_nightly_v1() from public, anon, authenticated, service_role;
comment on function public.guest_retention_nightly_v1() is 'S96 + cassy lessons: nightly (pg_cron guest-retention-nightly) purge of guest topics (365 days) and lessons never taught or since restored (180 days) with started / succeeded / failed heartbeats; returns rows deleted, or -1 after a failure.';

drop table if exists public.reply_templates;
drop table if exists public.cassy_draft_log;
drop table if exists public.airbnb_guest_messages;
alter table public.concierge_threads drop column if exists last_host_at;

create or replace function public.staff_access_allowed(
  p_role text,p_action text,p_disabled_at timestamptz,p_aal text
) returns boolean language sql immutable set search_path='' as $$
  select case
    when p_disabled_at is not null then false
    when p_role in ('owner','admin') then p_action in (
      'manage_staff','approve_payment','read_finance','read_operations','manage_operations',
      'inspect_cleaning','submit_cleaning','manage_inventory','manage_maintenance',
      'manage_privacy','manage_booking','approve_refund','publish_rate_policy','manage_guest_inbox','report_supply'
    )
    when p_role='finance' then p_action in ('approve_payment','read_finance','read_operations','approve_refund')
    when p_role='inspector' then p_action in ('read_operations','inspect_cleaning','submit_cleaning','report_supply')
    when p_role='cleaner' then p_action in ('read_operations','submit_cleaning','report_supply')
    when p_role='laundry' then p_action in ('read_operations','report_supply')
    when p_role='maintenance' then p_action in ('read_operations','manage_maintenance')
    else false end;
$$;
comment on function public.staff_access_allowed(text,text,timestamptz,text) is
  'Role/action matrix for named staff. p_aal is ignored since D-094 (2026-09-13). s110: report_supply (owner, admin, inspector, cleaner, laundry); laundry = read_operations + report_supply only.';
revoke all on function public.staff_access_allowed(text, text, timestamptz, text) from public, anon, authenticated, service_role;
grant execute on function public.staff_access_allowed(text, text, timestamptz, text) to service_role;

commit;
