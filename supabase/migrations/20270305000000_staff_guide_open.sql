-- staff_guide_open_20270305: the Cascade Staff app opens the guest guide with the person already signed in as staff (Today, "See what guests see").
-- No begin/commit: the apply runner wraps the file and the ledger row in one transaction.
-- Rollback: supabase/rollbacks/20270305_staff_guide_open.sql. Test: supabase/tests/database/staff_guide_open.sql.
--   guide_staff_sessions.staff_user_id   the account a session was made for. Null for a session made with the staff code or a remembered phone.
--   staff_guide_open_v1()                signed-in, active staff account, any role: {ok, token, expires_at, name}. Same kind of token as guide_staff_session_v1, for 2 hours.
--                                        One live session for each account: a new one ends the last. Counts in the same cap of 50 and ends when the staff code changes.
--                                        The app keeps the token in memory only. Everyone else gets {ok: false}.

do $g$ begin
  if to_regprocedure('public.r5_caller_role_v1()') is null or to_regprocedure('public.staff_display_name_v1(uuid)') is null
     or to_regprocedure('public.guide_staff_pin_fp_v1()') is null or to_regclass('public.guide_staff_sessions') is null then
    raise exception 'staff_guide_open needs guide_access (20270103000000) and r5_staff_names (20270128000000)' using errcode = '55000';
  end if;
end $g$;

alter table public.guide_staff_sessions add column if not exists staff_user_id uuid;

create or replace function public.staff_guide_open_v1()
returns jsonb language plpgsql volatile security definer set search_path = '' set lock_timeout = '2s' as $$
declare v_uid uuid := auth.uid(); v_fp text; v_token text; v_exp timestamptz := now() + interval '2 hours';
begin
  if v_uid is null or public.r5_caller_role_v1() is null then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  perform pg_advisory_xact_lock(hashtext('guide_staff_session')); -- the lock of every function that adds a staff session, for the cap of 50
  v_fp := public.guide_staff_pin_fp_v1();
  update public.guide_staff_sessions set expires_at = now() where staff_user_id = v_uid and expires_at > now(); -- an ended row goes with the next staff code sign-in, like the others
  if (select count(*) from public.guide_staff_sessions s where s.expires_at > now() and s.pin_fp = v_fp) >= 50 then
    return jsonb_build_object('ok', false, 'reason', 'busy');
  end if;
  v_token := encode(extensions.gen_random_bytes(32), 'hex');
  insert into public.guide_staff_sessions(token_hash, expires_at, pin_fp, staff_user_id)
  values (encode(extensions.digest(v_token, 'sha256'), 'hex'), v_exp, v_fp, v_uid);
  return jsonb_build_object('ok', true, 'token', v_token, 'expires_at', v_exp, 'name', public.staff_display_name_v1(v_uid));
exception when lock_not_available then
  return jsonb_build_object('ok', false, 'reason', 'busy');
end $$;

revoke all on function public.staff_guide_open_v1() from public, anon, authenticated, service_role;
grant execute on function public.staff_guide_open_v1() to authenticated;
comment on function public.staff_guide_open_v1() is 'The Staff app opens the guest guide signed in as the caller: a 2 hour staff session for an active staff account, one for each account.';
