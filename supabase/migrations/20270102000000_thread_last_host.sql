-- 20270102000000_thread_last_host.sql (D-472): concierge_thread_v1 also returns last_host_at, so the Staff Inbox sees a reply typed in Facebook.
-- Same access rule; create or replace keeps the grants. Also adds concierge_threads.book_card_at: when Cassy sent this chat its one booking card (null = never).
-- No begin/commit: the apply runner wraps it.
-- To undo: supabase/rollbacks/20270102_thread_last_host.sql.

do $guard$
declare v_got text;
begin
  if not exists (select 1 from pg_attribute where attrelid = 'public.concierge_threads'::regclass and attname = 'last_host_at' and not attisdropped) then
    raise exception 'thread last host: concierge_threads.last_host_at is missing (20261220000000 applied?)' using errcode = '55000';
  end if;
  select md5(replace(p.prosrc, chr(13), '')) into v_got from pg_proc p where p.oid = to_regprocedure('public.concierge_thread_v1(text)');
  if v_got is distinct from '1dc975916d0bfa4df92c1357302330d0' then
    raise exception 'thread last host: concierge_thread_v1 is not the body this release was cut from (md5 %)', v_got using errcode = '55000';
  end if;
end $guard$;

alter table public.concierge_threads add column if not exists book_card_at timestamptz;
comment on column public.concierge_threads.book_card_at is 'D-472: when Cassy sent this chat its one booking card. Null = never. Written by messenger-concierge only.';

create or replace function public.concierge_thread_v1(p_psid text)
returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare v jsonb;
begin
  if not public.current_staff_active(array['owner', 'admin']) then
    raise exception 'only an owner or admin can read conversations' using errcode = '42501';
  end if;
  select jsonb_build_object(
           'psid', t.psid, 'psid_short', left(md5(t.psid), 8), 'guest_name', t.guest_name,
           'updated_at', t.updated_at, 'human_until', t.human_until, 'last_risk', t.last_risk,
           'last_host_at', t.last_host_at,
           'history', case when jsonb_typeof(t.history) = 'array' then t.history else '[]'::jsonb end,
           'handoffs', coalesce((select jsonb_agg(jsonb_build_object(
                'id', h.id, 'status', h.status, 'risk', h.risk, 'guest_text', h.guest_text, 'sent_text', h.sent_text,
                'resolved_by', h.resolved_by, 'resolved_at', h.resolved_at, 'created_at', h.created_at) order by h.created_at)
              from public.concierge_handoffs h where h.psid = t.psid), '[]'::jsonb))
    into v
    from public.concierge_threads t
   where t.psid = p_psid;
  return v;
end;
$$;
