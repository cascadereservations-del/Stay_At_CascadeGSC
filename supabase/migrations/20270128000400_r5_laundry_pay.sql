-- r5_server_20270128 (5 of 7): the supplies person asks to be paid in the Cascade Staff app, like the cleaner (round 5, owner approval 2026-12-20;
-- build spec r5 "Server contracts" item 9; supplies rename 2026-12-21: the role is 'supplies', its old value 'laundry' counts the same).
-- Before: only submit_cleaning roles (owner, admin, inspector, cleaner) could ask, the supplies role had no pay row and no rate. After: a supplies
-- run (one saved hand-off, supplies_handoffs) is a pay line at the supplies rate in force that day. (File name kept from the first cut.)
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
--
-- WHAT IT ADDS
--   supplies_handoffs .pay_request_id / .paid_at / .paid_txn_id   the lock and the ledger link, like cleaning_sessions. A run in an open
--                                    request cannot go in a second one; a cancelled request frees its runs (trigger on staff_pay_requests).
--   staff_role_pay_rates             append-only, effective-dated rate per run for a role (today only 'supplies'), audited like
--                                    cleaner_rate_schedule. RLS on, no grant. No row is seeded: the owner sets the first rate.
--   admin_add_role_pay_rate_v1       owner/admin (manage_staff) ADD a rate row (never change one); p_role 'supplies' ('laundry' is stored as 'supplies').
--   admin_pay_rates_v1               the same answer plus 'roles': {supplies: {in_force, next, history}, laundry: the same object} (anchor patch: one key).
--   staff_pay_candidates_v1          a supplies caller gets the caller's unpaid runs as 'sessions' rows {id, date, type 'supplies', base, transport null},
--                                    role 'supplies', payee_name the registered name or null (anchor patch: one line before the submit_cleaning gate).
--   staff_pay_request_create_v2      a supplies caller's request is built from the caller's runs (p_sessions = run ids; claims, extras and advance lines
--                                    are refused as bad_request). Same idempotency, 20-line cap, answer shape and reasons (session_not_yours,
--                                    session_taken, no_rate, no_lines). Line {kind 'supplies', run_id, date, base, transport 0, amount, guest}.
--   staff_pay_settle_v1              knows the 'supplies' line (and 'laundry', the old word): checks the run is still held by the request, writes one
--                                    expense row per run (external_ref suppliesrun:<run id>, category cleaning) and stamps the run paid (two anchor patches).
-- Patches read the live body (pg_get_functiondef), check each anchor occurs exactly once (else 55000, nothing changes) and are skipped when
-- the r5 marker is already there, so a second apply changes nothing. Rollback: supabase/rollbacks/20270128_r5_laundry_pay.sql

do $g$
begin
  if to_regclass('public.supplies_handoffs') is null or to_regprocedure('public.r5_caller_role_v1()') is null then
    raise exception 'r5 supplies pay: apply 20270128000000_r5_staff_names.sql and 20270128000300_r5_reports.sql first' using errcode = '55000';
  end if;
  if to_regprocedure('public.staff_pay_request_create_v2(jsonb,uuid[],jsonb,jsonb,text)') is null or to_regprocedure('public.staff_pay_candidates_v1()') is null
     or to_regprocedure('public.staff_pay_settle_v1(uuid,bigint,text,text,jsonb)') is null or to_regprocedure('public.admin_pay_rates_v1(uuid)') is null then
    raise exception 'r5 supplies pay: the staff pay functions are missing (s99 / s135 applied?)' using errcode = '55000';
  end if;
end $g$;

-- 1. runs carry the lock ----------------------------------------------------------------------------------------------------------------------------
alter table public.supplies_handoffs add column if not exists pay_request_id uuid references public.staff_pay_requests(id) on delete set null;
alter table public.supplies_handoffs add column if not exists paid_at timestamptz;
alter table public.supplies_handoffs add column if not exists paid_txn_id uuid;
create index if not exists supplies_handoffs_pay_request_idx on public.supplies_handoffs(pay_request_id) where pay_request_id is not null;

create or replace function public.staff_pay_release_supplies_runs()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.status = 'cancelled' and old.status is distinct from 'cancelled' then
    update public.supplies_handoffs set pay_request_id = null where pay_request_id = new.id and paid_at is null;
  end if;
  return null;
end $$;
revoke all on function public.staff_pay_release_supplies_runs() from public, anon, authenticated, service_role;
drop trigger if exists staff_pay_release_supplies_runs on public.staff_pay_requests;
create trigger staff_pay_release_supplies_runs after update of status on public.staff_pay_requests
  for each row execute function public.staff_pay_release_supplies_runs();

-- 2. the supplies rate ----------------------------------------------------------------------------------------------------------------------------------
create table if not exists public.staff_role_pay_rates (
  id             uuid primary key default gen_random_uuid(),
  property_id    uuid not null references public.properties(id),
  role           text not null check (role in ('supplies')),
  effective_from date not null,
  rate           numeric(10,2) not null check (rate >= 1 and rate <= 10000),
  note           text not null check (char_length(note) between 3 and 500),
  created_by     uuid,
  created_at     timestamptz not null default now(),
  unique (property_id, role, effective_from)
);
alter table public.staff_role_pay_rates enable row level security;
revoke all on public.staff_role_pay_rates from public, anon, authenticated, service_role;
create or replace function public.staff_role_pay_rates_append_only() returns trigger language plpgsql set search_path = '' as $$
begin
  raise exception using errcode = '55000', message = 'pay rates are append-only: add a new effective-dated rate instead of changing history';
end $$;
revoke all on function public.staff_role_pay_rates_append_only() from public, anon, authenticated, service_role;
drop trigger if exists staff_role_pay_rates_append_only on public.staff_role_pay_rates;
create trigger staff_role_pay_rates_append_only before update or delete on public.staff_role_pay_rates
  for each row execute function public.staff_role_pay_rates_append_only();
drop trigger if exists admin_audit_row on public.staff_role_pay_rates;
create trigger admin_audit_row after insert on public.staff_role_pay_rates for each row execute function public.admin_audit_row_v1();
comment on table public.staff_role_pay_rates is 'r5: the pay per run for a non-cleaning role (supplies), effective-dated and append-only like cleaner_rate_schedule. Written by admin_add_role_pay_rate_v1 only.';

create or replace function public.staff_role_pay_rate_v1(p_property_id uuid, p_role text, p_date date)
returns numeric language sql stable security definer set search_path = '' as $$
  select r.rate from public.staff_role_pay_rates r
   where r.property_id = p_property_id and r.role = p_role and r.effective_from <= p_date
   order by r.effective_from desc limit 1;
$$;
revoke all on function public.staff_role_pay_rate_v1(uuid, text, date) from public, anon, authenticated, service_role;

create or replace function public.staff_role_pay_rates_json_v1(p_property_id uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  with t as (select public.manila_today() d)
  select jsonb_build_object('supplies', o.v, 'laundry', o.v) from (select jsonb_build_object(
    'in_force', (select to_jsonb(x) from (select r.id, r.effective_from, r.rate, r.note, r.created_at from public.staff_role_pay_rates r, t
                  where r.property_id = p_property_id and r.role = 'supplies' and r.effective_from <= t.d order by r.effective_from desc limit 1) x),
    'next',     (select to_jsonb(x) from (select r.id, r.effective_from, r.rate, r.note, r.created_at from public.staff_role_pay_rates r, t
                  where r.property_id = p_property_id and r.role = 'supplies' and r.effective_from > t.d order by r.effective_from limit 1) x),
    'history',  coalesce((select jsonb_agg(to_jsonb(x) order by x.effective_from desc) from (select r.id, r.effective_from, r.rate, r.note, r.created_at
                  from public.staff_role_pay_rates r where r.property_id = p_property_id and r.role = 'supplies' order by r.effective_from desc limit 50) x), '[]'::jsonb)) v) o;
$$;
revoke all on function public.staff_role_pay_rates_json_v1(uuid) from public, anon, authenticated, service_role;

create or replace function public.admin_add_role_pay_rate_v1(p_property_id uuid, p_role text, p_effective_from date, p_rate numeric, p_note text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_today date := public.manila_today(); v_note text := btrim(coalesce(p_note, '')); v_latest date; v_row public.staff_role_pay_rates%rowtype;
begin
  if p_role = 'laundry' then p_role := 'supplies'; end if;  -- the old word for the same role
  perform public.admin_require('manage_staff', p_property_id);
  if not exists (select 1 from public.properties where id = p_property_id) then raise exception using errcode = 'P0002', message = 'property not found'; end if;
  if p_role is null or p_role not in ('supplies') then raise exception using errcode = '22023', message = 'only the supplies rate is set here; the cleaning rate is admin_add_pay_rate_v1'; end if;
  if p_effective_from is null then raise exception using errcode = '22023', message = 'a start date is required'; end if;
  if p_rate is null or p_rate < 1 or p_rate > 10000 or p_rate <> round(p_rate, 2) then raise exception using errcode = '22023', message = 'the rate must be between 1 and 10,000'; end if;
  if char_length(v_note) < 3 or char_length(v_note) > 500 then raise exception using errcode = '22023', message = 'a note of 3 to 500 characters is required'; end if;
  if p_effective_from > v_today + 366 then raise exception using errcode = '22023', message = 'the start date is more than a year away'; end if;
  perform pg_advisory_xact_lock(hashtext('role_pay_rate:' || p_property_id::text || ':' || p_role));
  select * into v_row from public.staff_role_pay_rates where property_id = p_property_id and role = p_role and effective_from = p_effective_from;
  if found then
    if v_row.rate = p_rate then return jsonb_build_object('ok', true, 'id', v_row.id, 'role', p_role, 'effective_from', v_row.effective_from, 'rate', v_row.rate, 'replayed', true); end if;
    raise exception using errcode = '22023', message = 'a rate already starts on that date; history is never changed, pick a later date';
  end if;
  select max(effective_from) into v_latest from public.staff_role_pay_rates where property_id = p_property_id and role = p_role;
  if v_latest is not null and p_effective_from <= v_latest then raise exception using errcode = '22023', message = format('a new rate must start after the latest one (%s)', v_latest); end if;
  perform public.admin_audit_context_v1(v_note, null, null);
  insert into public.staff_role_pay_rates(property_id, role, effective_from, rate, note, created_by) values (p_property_id, p_role, p_effective_from, p_rate, v_note, auth.uid())
  returning * into v_row;
  return jsonb_build_object('ok', true, 'id', v_row.id, 'role', p_role, 'effective_from', v_row.effective_from, 'rate', v_row.rate, 'replayed', false);
end $$;
revoke all on function public.admin_add_role_pay_rate_v1(uuid, text, date, numeric, text) from public, anon, service_role;
grant execute on function public.admin_add_role_pay_rate_v1(uuid, text, date, numeric, text) to authenticated;
comment on function public.admin_add_role_pay_rate_v1(uuid, text, date, numeric, text) is 'r5: ADD an effective-dated pay rate per run for the supplies role (p_role supplies; laundry is stored as supplies). Owner/admin (manage_staff); append-only; audited with the note as the reason.';

-- 3. the supplies side of the staff pay functions --------------------------------------------------------------------------------------------------
create or replace function public.staff_pay_supplies_caller_v1(p_property_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select auth.uid() is not null and public.r5_is_supplies_role(public.r5_caller_role_v1()) and public.current_staff_authorized('report_supply', p_property_id);
$$;
revoke all on function public.staff_pay_supplies_caller_v1(uuid) from public, anon, authenticated, service_role;

create or replace function public.staff_pay_supplies_candidates_v1(p_property_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); v_runs jsonb; v_reqs jsonb;
begin
  if not public.staff_pay_supplies_caller_v1(p_property_id) then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', x.id, 'date', x.d, 'type', 'supplies', 'base', public.staff_role_pay_rate_v1(p_property_id, 'supplies', x.d), 'transport', null)
                            order by x.d, x.handed_at), '[]'::jsonb)
    into v_runs
    from (select h.id, h.handed_at, (h.handed_at at time zone 'Asia/Manila')::date d from public.supplies_handoffs h
           where h.property_id = p_property_id and h.handed_by = v_uid and h.pay_request_id is null and h.paid_at is null) x;
  select coalesce(jsonb_agg(jsonb_build_object('ref', q.ref, 'status', q.status, 'total', q.total_amount, 'created_at', q.created_at, 'paid_at', q.paid_at) order by q.created_at desc), '[]'::jsonb)
    into v_reqs
    from (select * from public.staff_pay_requests where payee_user_id = v_uid order by created_at desc limit 5) q;
  return jsonb_build_object('ok', true, 'role', 'supplies', 'payee_name', public.staff_display_name_v1(v_uid), 'sessions', v_runs, 'claims', '[]'::jsonb,
                            'missing_reports', '[]'::jsonb, 'requests', v_reqs, 'reports_owed', '[]'::jsonb, 'advance', '[]'::jsonb);
end $$;
revoke all on function public.staff_pay_supplies_candidates_v1(uuid) from public, anon, authenticated, service_role;

create or replace function public.staff_pay_supplies_create_v1(p_property_id uuid, p_sessions jsonb, p_claim_ids uuid[], p_extras jsonb, p_advance jsonb, p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  c_uuid constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
  v_uid uuid := auth.uid(); v_req public.staff_pay_requests%rowtype; h public.supplies_handoffs%rowtype;
  v_e jsonb; v_ids uuid[] := '{}'; v_lines jsonb := '[]'::jsonb; v_total numeric := 0; v_date date; v_rate numeric; v_guest text;
begin
  if not public.staff_pay_supplies_caller_v1(p_property_id) then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 80 then return jsonb_build_object('ok', false, 'reason', 'bad_request'); end if;
  perform pg_advisory_xact_lock(hashtextextended('staff_pay_create:' || v_uid::text || ':' || p_idempotency_key, 0));
  select * into v_req from public.staff_pay_requests where payee_user_id = v_uid and idempotency_key = p_idempotency_key;
  if found then
    if v_req.status = 'cancelled' then return jsonb_build_object('ok', false, 'reason', 'key_cancelled', 'ref', v_req.ref); end if;
    return jsonb_build_object('ok', true, 'replay', true, 'request_id', v_req.id, 'ref', v_req.ref, 'status', v_req.status,
                              'total', v_req.total_amount, 'payee_name', v_req.payee_name, 'lines', v_req.lines, 'finance_message_id', v_req.finance_message_id);
  end if;
  if coalesce(cardinality(p_claim_ids), 0) > 0
     or (p_extras is not null and jsonb_typeof(p_extras) = 'array' and jsonb_array_length(p_extras) > 0)
     or (p_advance is not null and jsonb_typeof(p_advance) = 'array' and jsonb_array_length(p_advance) > 0) then
    return jsonb_build_object('ok', false, 'reason', 'bad_request');  -- a supplies request carries runs only
  end if;
  if p_sessions is null or jsonb_typeof(p_sessions) <> 'array' then p_sessions := '[]'::jsonb; end if;
  for v_e in select value from jsonb_array_elements(p_sessions) order by value->>'id' loop
    if jsonb_typeof(v_e) <> 'object' or coalesce(v_e->>'id', '') !~* c_uuid or (v_e->>'id')::uuid = any(v_ids) then
      return jsonb_build_object('ok', false, 'reason', 'bad_request');
    end if;
    v_ids := v_ids || (v_e->>'id')::uuid;
    select * into h from public.supplies_handoffs where id = (v_e->>'id')::uuid for update;
    if not found or h.property_id <> p_property_id or h.handed_by is distinct from v_uid then return jsonb_build_object('ok', false, 'reason', 'session_not_yours'); end if;
    if h.pay_request_id is not null or h.paid_at is not null then return jsonb_build_object('ok', false, 'reason', 'session_taken'); end if;
    v_date := (h.handed_at at time zone 'Asia/Manila')::date;
    v_rate := public.staff_role_pay_rate_v1(p_property_id, 'supplies', v_date);
    if v_rate is null then return jsonb_build_object('ok', false, 'reason', 'no_rate', 'date', v_date); end if;
    select nullif(split_part(btrim(coalesce(e.guest_name, '')), ' ', 1), '') into v_guest from public.calendar_events e where e.property_id = h.property_id and e.uid = h.stay_uid;
    v_lines := v_lines || jsonb_strip_nulls(jsonb_build_object('kind', 'supplies', 'run_id', h.id, 'date', v_date, 'type', 'supplies',
                                                               'base', v_rate, 'transport', 0, 'amount', v_rate, 'guest', v_guest));
    v_total := v_total + v_rate;
  end loop;
  if jsonb_array_length(v_lines) = 0 then return jsonb_build_object('ok', false, 'reason', 'no_lines'); end if;
  if jsonb_array_length(v_lines) > 20 then return jsonb_build_object('ok', false, 'reason', 'too_many_lines'); end if;
  select coalesce(jsonb_agg(l order by l->>'date', l->>'run_id'), '[]'::jsonb) into v_lines from jsonb_array_elements(v_lines) l;
  insert into public.staff_pay_requests(property_id, payee_user_id, payee_name, idempotency_key, lines, total_amount)
  values (p_property_id, v_uid, coalesce(public.staff_display_name_v1(v_uid), 'Supplies team'), p_idempotency_key, v_lines, v_total) returning * into v_req;
  update public.supplies_handoffs set pay_request_id = v_req.id where id = any(v_ids);
  return jsonb_build_object('ok', true, 'request_id', v_req.id, 'ref', v_req.ref, 'status', v_req.status, 'total', v_req.total_amount,
                            'payee_name', v_req.payee_name, 'lines', v_req.lines, 'finance_message_id', null);
end $$;
revoke all on function public.staff_pay_supplies_create_v1(uuid, jsonb, uuid[], jsonb, jsonb, text) from public, anon, authenticated, service_role;

-- settle helpers (called from staff_pay_settle_v1, which runs as its owner)
create or replace function public.staff_pay_supplies_line_ok_v1(p_request_id uuid, p_line jsonb)
returns boolean language plpgsql security definer set search_path = '' as $$
declare h public.supplies_handoffs%rowtype;
begin
  if coalesce(p_line->>'run_id', '') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then return false; end if;
  select * into h from public.supplies_handoffs where id = (p_line->>'run_id')::uuid for update;
  return found and h.paid_at is null and h.pay_request_id is not distinct from p_request_id
     and not exists (select 1 from public.transactions t where t.external_ref in ('suppliesrun:' || h.id, 'laundryrun:' || h.id) and t.status <> 'void');
end $$;
revoke all on function public.staff_pay_supplies_line_ok_v1(uuid, jsonb) from public, anon, authenticated, service_role;

create or replace function public.staff_pay_supplies_settle_line_v1(p_request_id uuid, p_property_id uuid, p_payee text, p_ref text, p_line jsonb, p_logged_by text)
returns uuid language plpgsql security definer set search_path = '' as $$
declare v_txn uuid; v_id uuid := (p_line->>'run_id')::uuid;
begin
  insert into public.transactions(property_id, txn_type, category, status, source, gross_amount, payee_name, transaction_date, external_ref, notes, logged_by)
  values (p_property_id, 'expense', 'cleaning', 'confirmed', 'cleaner_fee', (p_line->>'amount')::numeric, p_payee, (p_line->>'date')::date,
          'suppliesrun:' || v_id, 'Supplies - ' || p_payee || ', ' || (p_line->>'date') || '. Pay request ' || p_ref || '.', p_logged_by)
  returning id into v_txn;
  update public.supplies_handoffs set paid_at = now(), paid_txn_id = v_txn where id = v_id and pay_request_id = p_request_id;
  return v_txn;
end $$;
revoke all on function public.staff_pay_supplies_settle_line_v1(uuid, uuid, text, text, jsonb, text) from public, anon, authenticated, service_role;

-- 4. anchor patches of the live bodies -----------------------------------------------------------------------------------------------------------
do $p$
declare
  v_def text; v_n int;
  c_mark constant text := '-- r5 supplies';
  c_gate constant text := '  if v_uid is null or not public.current_staff_authorized(''submit_cleaning'', c_prop) then';
  c_cand constant text := '  if v_uid is not null and public.staff_pay_supplies_caller_v1(c_prop) then return public.staff_pay_supplies_candidates_v1(c_prop); end if; -- r5 supplies' || chr(10);
  c_crea constant text := '  if v_uid is not null and public.staff_pay_supplies_caller_v1(c_prop) then -- r5 supplies' || chr(10)
                          || '    return public.staff_pay_supplies_create_v1(c_prop, p_sessions, p_claim_ids, p_extras, p_advance, p_idempotency_key);' || chr(10)
                          || '  end if;' || chr(10);
  c_s1 constant text := '    elsif v_l->>''kind'' is distinct from ''advance'' then';
  c_s1n constant text := '    elsif v_l->>''kind'' in (''supplies'', ''laundry'') then -- r5 supplies: the run must still be held by this request and not yet paid' || chr(10)
                         || '      if not public.staff_pay_supplies_line_ok_v1(v_r.id, v_l) then' || chr(10)
                         || '        return jsonb_build_object(''ok'', false, ''reason'', ''already_paid'', ''date'', v_l->>''date'', ''status'', v_r.status);' || chr(10)
                         || '      end if;' || chr(10);
  c_s2 constant text := '    else -- S94 advance:';
  c_s2n constant text := '    elsif v_l->>''kind'' in (''supplies'', ''laundry'') then -- r5 supplies: one expense row per run' || chr(10)
                         || '      perform public.staff_pay_supplies_settle_line_v1(v_r.id, v_r.property_id, v_r.payee_name, v_r.ref, v_l, case when v_web then p_actor else ''Telegram: '' || p_actor end);' || chr(10);
  c_ar constant text := '''history'', v_hist);';
  c_arn constant text := '''history'', v_hist, ''roles'', public.staff_role_pay_rates_json_v1(p_property_id)); -- r5 supplies';
begin
  -- candidates
  v_def := replace(pg_get_functiondef('public.staff_pay_candidates_v1()'::regprocedure), chr(13), '');
  if position(c_mark in v_def) = 0 then
    v_n := (length(v_def) - length(replace(v_def, c_gate, ''))) / length(c_gate);
    if v_n <> 1 then raise exception 'r5 supplies pay: staff_pay_candidates_v1 has the submit_cleaning gate % times (want 1)', v_n using errcode = '55000'; end if;
    execute replace(v_def, c_gate, c_cand || c_gate);
  end if;
  -- create_v2
  v_def := replace(pg_get_functiondef('public.staff_pay_request_create_v2(jsonb,uuid[],jsonb,jsonb,text)'::regprocedure), chr(13), '');
  if position(c_mark in v_def) = 0 then
    v_n := (length(v_def) - length(replace(v_def, c_gate, ''))) / length(c_gate);
    if v_n <> 1 then raise exception 'r5 supplies pay: staff_pay_request_create_v2 has the submit_cleaning gate % times (want 1)', v_n using errcode = '55000'; end if;
    execute replace(v_def, c_gate, c_crea || c_gate);
  end if;
  -- settle
  v_def := replace(pg_get_functiondef('public.staff_pay_settle_v1(uuid,bigint,text,text,jsonb)'::regprocedure), chr(13), '');
  if position(c_mark in v_def) = 0 then
    if (length(v_def) - length(replace(v_def, c_s1, ''))) / length(c_s1) <> 1 or (length(v_def) - length(replace(v_def, c_s2, ''))) / length(c_s2) <> 1 then
      raise exception 'r5 supplies pay: staff_pay_settle_v1 does not carry each line-kind anchor exactly once' using errcode = '55000';
    end if;
    execute replace(replace(v_def, c_s1, c_s1n || c_s1), c_s2, c_s2n || c_s2);
  end if;
  -- admin_pay_rates_v1
  v_def := replace(pg_get_functiondef('public.admin_pay_rates_v1(uuid)'::regprocedure), chr(13), '');
  if position(c_mark in v_def) = 0 then
    v_n := (length(v_def) - length(replace(v_def, c_ar, ''))) / length(c_ar);
    if v_n <> 1 then raise exception 'r5 supplies pay: admin_pay_rates_v1 has the history key % times (want 1)', v_n using errcode = '55000'; end if;
    execute replace(v_def, c_ar, c_arn);
  end if;
end $p$;

-- 5. post-check ------------------------------------------------------------------------------------------------------------------------------------
do $c$
begin
  if position('staff_pay_supplies_candidates_v1' in (select prosrc from pg_proc where oid = 'public.staff_pay_candidates_v1()'::regprocedure)) = 0
     or position('staff_pay_supplies_create_v1' in (select prosrc from pg_proc where oid = 'public.staff_pay_request_create_v2(jsonb,uuid[],jsonb,jsonb,text)'::regprocedure)) = 0
     or position('staff_pay_supplies_settle_line_v1' in (select prosrc from pg_proc where oid = 'public.staff_pay_settle_v1(uuid,bigint,text,text,jsonb)'::regprocedure)) = 0
     or position('staff_role_pay_rates_json_v1' in (select prosrc from pg_proc where oid = 'public.admin_pay_rates_v1(uuid)'::regprocedure)) = 0 then
    raise exception 'r5 supplies pay: a patched body did not take' using errcode = '55000';
  end if;
  if not (select bool_and(prosecdef) from pg_proc where oid in ('public.staff_pay_candidates_v1()'::regprocedure, 'public.staff_pay_request_create_v2(jsonb,uuid[],jsonb,jsonb,text)'::regprocedure,
                                                                 'public.staff_pay_settle_v1(uuid,bigint,text,text,jsonb)'::regprocedure, 'public.admin_pay_rates_v1(uuid)'::regprocedure)) then
    raise exception 'r5 supplies pay: a patched function is no longer security definer' using errcode = '55000';
  end if;
end $c$;
