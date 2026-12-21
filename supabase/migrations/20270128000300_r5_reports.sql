-- r5_server_20270128 (4 of 7): cleaning and supplies reports inside the Cascade Staff app 3.9.0 (round 5, owner approval 2026-12-20).
-- Build spec r5 "Server contracts" items 2, 3, 4 and 5. Today a submitted cleaning report is seen in the e-mail or five taps deep in the old
-- admin dashboard, and a supplies hand-off is not saved at all. Supplies rename 2026-12-21 (owner: "rename laundry (word and function) to
-- supplies"): the role is 'supplies' (its old value 'laundry' counts the same), the report kind is 'supplies' ('laundry' is read as 'supplies').
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
--
-- WHAT IT ADDS
--   supplies_handoffs                one row per stay the supplies person marks ready (items packed, short items, note, who, when). Written only by
--                                    supplies_handoff_log_v1; RLS on, no grant to any client role. Hand-offs before this release were never saved.
--   supplies_handoff_log_v1(text, jsonb, text)  supplies role only (old value laundry too): saves (or updates) the hand-off of a confirmed stay that checks in by
--                                    tomorrow (Manila). items: up to 60 of {name, qty?, done?, short?} or plain strings. Same stay again = the same
--                                    row, version + 1, handed_at = now(); a review mark older than handed_at no longer counts (review fix: the
--                                    re-saved hand-off reads as unreviewed again, and the next mark replaces the old one; no row is deleted).
--   supplies_handoff_log_v1(text, jsonb, text)   the old name: a thin wrapper of supplies_handoff_log_v1 (same answer).
--   cleaning_report_reviews          one shared "reviewed" mark per report (cleaning session or supplies hand-off). RLS on, no grant.
--   cleaning_reports_v1(text, int)   owner/admin/finance (read_finance): the latest reports, kind 'cleaning' (cleaning_sessions) or 'supplies'
--                                    (supplies_handoffs; 'laundry' is read as 'supplies'): {id, kind, stay_uid, guest_first, submitted_at, by_name, issues, reviewed_at, reviewed_by_name,
--                                    next_stay_uid, next_guest_first} (review fix: the arriving stay the clean prepared; a hand-off: its own stay).
--   r5_report_next_stay_v1(...)      internal: that arriving stay. No grant.
--   cleaning_report_v1(uuid)         owner/admin/finance: one report with its sections (from checklist_details), issues, meters, the photo paths
--                                    still in the private cleaning-photos bucket, the review mark. email_sent_at is null: no table records when
--                                    the e-mail went (email_archived = the Apps Script answered and the Drive archive is stored).
--   cleaning_report_review_v1(uuid)  owner/admin: marks a report reviewed, once for everybody (idempotent: a second mark returns the first).
--   index                            cleaning_sessions (property_id, cleaned_at desc).
-- Names come from the registered accounts (staff_display_name_v1), the typed cleaner name only when the account has none; with neither,
-- by_name is null (never a role word: the app shows the team word).
-- Rollback: supabase/rollbacks/20270128_r5_reports.sql (DATA LOSS by design: hand-offs and review marks).

do $g$
begin
  if to_regprocedure('public.r5_caller_role_v1()') is null or to_regprocedure('public.staff_display_name_v1(uuid)') is null then
    raise exception 'r5 reports: apply 20270128000000_r5_staff_names.sql first' using errcode = '55000';
  end if;
end $g$;

-- 1. supplies hand-offs ---------------------------------------------------------------------------------------------------------------------------
create table if not exists public.supplies_handoffs (
  id          uuid primary key default gen_random_uuid(),
  property_id uuid not null references public.properties(id),
  stay_uid    text not null check (btrim(stay_uid) <> '' and char_length(stay_uid) <= 200),
  items       jsonb not null default '[]'::jsonb check (jsonb_typeof(items) = 'array' and jsonb_array_length(items) <= 60),
  note        text check (note is null or char_length(note) between 1 and 500),
  handed_by   uuid not null references public.staff_access_profiles(user_id),
  handed_at   timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  version     integer not null default 1,
  unique (property_id, stay_uid)
);
create index if not exists supplies_handoffs_property_at_idx on public.supplies_handoffs(property_id, handed_at desc);
create index if not exists supplies_handoffs_by_idx on public.supplies_handoffs(handed_by, handed_at desc);
alter table public.supplies_handoffs enable row level security;
revoke all on public.supplies_handoffs from public, anon, authenticated, service_role;
comment on table public.supplies_handoffs is 'r5: a supplies hand-off (the stay''s linen and supplies marked ready), one per stay. Written by supplies_handoff_log_v1 only; read through cleaning_reports_v1 / cleaning_report_v1. Earlier hand-offs were never saved.';

create or replace function public.supplies_handoff_log_v1(p_stay_uid text, p_items jsonb default '[]'::jsonb, p_note text default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare
  v_uid uuid := auth.uid(); v_role text := public.r5_caller_role_v1();
  e public.calendar_events%rowtype; v_n int; v_x jsonb; v_name text; v_qty int; v_items jsonb := '[]'::jsonb; v_note text; v_id uuid; v_ver int; v_new boolean;
begin
  if v_uid is null or not public.r5_is_supplies_role(v_role) then raise exception 'forbidden' using errcode = '42501'; end if;
  if p_stay_uid is null or btrim(p_stay_uid) = '' then raise exception 'uid_required' using errcode = '22023'; end if;
  select count(*) into v_n from public.calendar_events x where x.uid = p_stay_uid and x.status = 'confirmed' and public.current_staff_authorized('report_supply', x.property_id);
  if v_n = 0 then raise exception 'stay_not_found' using errcode = 'P0002'; end if;
  if v_n > 1 then raise exception 'stay_ambiguous' using errcode = '22023'; end if;
  select * into e from public.calendar_events x where x.uid = p_stay_uid and x.status = 'confirmed' and public.current_staff_authorized('report_supply', x.property_id);
  -- review fix: only a stay that checks in by tomorrow (Manila)
  if e.checkin_date > (now() at time zone 'Asia/Manila')::date + 1 then raise exception 'stay_too_far_ahead' using errcode = '22023'; end if;
  if p_items is null then p_items := '[]'::jsonb; end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) > 60 then raise exception 'bad_items' using errcode = '22023'; end if;
  for v_x in select value from jsonb_array_elements(p_items) loop
    if jsonb_typeof(v_x) = 'string' then v_x := jsonb_build_object('name', v_x #>> '{}'); end if;
    if jsonb_typeof(v_x) <> 'object' then raise exception 'bad_items' using errcode = '22023'; end if;
    v_name := btrim(regexp_replace(coalesce(v_x ->> 'name', v_x ->> 'text', ''), '[[:cntrl:]]+', ' ', 'g'));
    if char_length(v_name) not between 1 and 80 then raise exception 'bad_items' using errcode = '22023'; end if;
    v_qty := null;
    if v_x ? 'qty' and jsonb_typeof(v_x -> 'qty') <> 'null' then
      if jsonb_typeof(v_x -> 'qty') <> 'number' or (v_x ->> 'qty')::numeric <> round((v_x ->> 'qty')::numeric) or (v_x ->> 'qty')::numeric not between 0 and 99 then
        raise exception 'bad_items' using errcode = '22023';
      end if;
      v_qty := (v_x ->> 'qty')::int;
    end if;
    if (v_x ? 'done' and jsonb_typeof(v_x -> 'done') not in ('boolean', 'null')) or (v_x ? 'short' and jsonb_typeof(v_x -> 'short') not in ('boolean', 'null')) then
      raise exception 'bad_items' using errcode = '22023';
    end if;
    v_items := v_items || jsonb_build_array(jsonb_build_object('name', v_name, 'qty', v_qty,
      'done', coalesce((v_x ->> 'done')::boolean, true), 'short', coalesce((v_x ->> 'short')::boolean, false)));
  end loop;
  v_note := nullif(btrim(left(regexp_replace(coalesce(p_note, ''), '[[:cntrl:]]+', ' ', 'g'), 500)), '');

  insert into public.supplies_handoffs as h (property_id, stay_uid, items, note, handed_by)
  values (e.property_id, e.uid, v_items, v_note, v_uid)
  on conflict (property_id, stay_uid) do update set items = excluded.items, note = excluded.note, handed_at = now(), updated_at = now(), version = h.version + 1
  returning h.id, h.version, (h.xmax = 0) into v_id, v_ver, v_new;
  return jsonb_build_object('ok', true, 'id', v_id, 'stay_uid', e.uid, 'created', v_new, 'version', v_ver);
end $$;
revoke all on function public.supplies_handoff_log_v1(text, jsonb, text) from public, anon, service_role;
grant execute on function public.supplies_handoff_log_v1(text, jsonb, text) to authenticated;
comment on function public.supplies_handoff_log_v1(text, jsonb, text) is 'r5: the supplies person saves the hand-off when marking a stay ready (items [{name, qty?, done?, short?}] or strings, note). Supplies role only (old value laundry too); a confirmed stay of its house that checks in by tomorrow (Manila; else 22023 stay_too_far_ahead). One row per stay (again = update, version + 1, handed_at now; an older review mark stops counting).';

-- the old name, kept as a thin wrapper (nothing live calls it; the 3.9.0 app may until it reads supplies_handoff_log_v1)
create or replace function public.laundry_handoff_log_v1(p_stay_uid text, p_items jsonb default '[]'::jsonb, p_note text default null)
returns jsonb language sql volatile security definer set search_path = '' as $$
  select public.supplies_handoff_log_v1(p_stay_uid, p_items, p_note);
$$;
revoke all on function public.laundry_handoff_log_v1(text, jsonb, text) from public, anon, service_role;
grant execute on function public.laundry_handoff_log_v1(text, jsonb, text) to authenticated;
comment on function public.laundry_handoff_log_v1(text, jsonb, text) is 'r5: the old name of supplies_handoff_log_v1 (supplies rename 2026-12-21). Same arguments, gate and answer.';

-- 2. the shared review mark ------------------------------------------------------------------------------------------------------------------------
create table if not exists public.cleaning_report_reviews (
  report_id   uuid primary key,
  kind        text not null check (kind in ('cleaning', 'supplies')),
  property_id uuid not null references public.properties(id),
  reviewed_by uuid not null references public.staff_access_profiles(user_id),
  reviewed_at timestamptz not null default now()
);
alter table public.cleaning_report_reviews enable row level security;
revoke all on public.cleaning_report_reviews from public, anon, authenticated, service_role;
comment on table public.cleaning_report_reviews is 'r5: one shared reviewed mark per report (cleaning_sessions.id or supplies_handoffs.id). Written by cleaning_report_review_v1 only.';

create index if not exists cleaning_sessions_property_cleaned_idx on public.cleaning_sessions(property_id, cleaned_at desc);

-- review fix: the stay a clean prepared (the first confirmed check-in on or after the departure it followed, else on or after the clean's Manila day)
create or replace function public.r5_report_next_stay_v1(p_property_id uuid, p_checkout date, p_cleaned_at timestamptz, p_prev_uid text)
returns table(uid text, guest_name text) language sql stable security definer set search_path = '' as $$
  select e.uid, e.guest_name from public.calendar_events e
   where e.property_id = p_property_id and e.status = 'confirmed'
     and e.checkin_date >= coalesce(p_checkout, (p_cleaned_at at time zone 'Asia/Manila')::date)
     and e.uid is distinct from p_prev_uid
   order by e.checkin_date, e.uid limit 1;
$$;
revoke all on function public.r5_report_next_stay_v1(uuid, date, timestamptz, text) from public, anon, authenticated, service_role;
comment on function public.r5_report_next_stay_v1(uuid, date, timestamptz, text) is 'r5 (internal): the arriving stay a cleaning report prepared (first confirmed check-in on or after its departure date, else the clean''s Manila day).';

-- 3. the list ---------------------------------------------------------------------------------------------------------------------------------------
create or replace function public.cleaning_reports_v1(p_kind text default 'cleaning', p_limit integer default 30)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_role text := public.r5_caller_role_v1(); v_limit int := least(greatest(coalesce(p_limit, 30), 1), 100); v_rows jsonb;
begin
  if auth.uid() is null or v_role is null or not public.staff_access_allowed(v_role, 'read_finance', null, null) then raise exception 'forbidden' using errcode = '42501'; end if;
  if p_kind = 'laundry' then p_kind := 'supplies'; end if;  -- the old word for the same reports
  if p_kind is null or p_kind not in ('cleaning', 'supplies') then raise exception 'kind_invalid' using errcode = '22023'; end if;
  if p_kind = 'cleaning' then
    select coalesce(jsonb_agg(to_jsonb(x) order by x.submitted_at desc, x.id), '[]'::jsonb) into v_rows from (
      select cs.id, 'cleaning'::text as kind, ev.uid as stay_uid,
             nullif(split_part(btrim(coalesce(nullif(btrim(cs.last_guest_name), ''), ev.guest_name, '')), ' ', 1), '') as guest_first,
             cs.cleaned_at as submitted_at,
             coalesce(public.staff_display_name_v1(cs.submitted_by_user_id), nullif(btrim(cs.cleaner_name), '')) as by_name,
             coalesce(cs.issue_count, 0) as issues, rv.reviewed_at, public.staff_display_name_v1(rv.reviewed_by) as reviewed_by_name,
             nx.uid as next_stay_uid, nullif(split_part(btrim(coalesce(nx.guest_name, '')), ' ', 1), '') as next_guest_first
        from public.cleaning_sessions cs
        left join lateral (select e.uid, e.guest_name from public.calendar_events e
                            where e.property_id = cs.property_id and e.status = 'confirmed' and cs.checkout_date is not null and e.checkout_date = cs.checkout_date
                              and (cs.checkin_date is null or e.checkin_date = cs.checkin_date)
                            order by e.checkin_date desc, e.uid limit 1) ev on true
        left join lateral (select n.uid, n.guest_name from public.r5_report_next_stay_v1(cs.property_id, cs.checkout_date, cs.cleaned_at, ev.uid) n) nx on true
        left join public.cleaning_report_reviews rv on rv.report_id = cs.id
       where cs.property_id in (select p.id from public.properties p where public.current_staff_authorized('read_finance', p.id))
       order by cs.cleaned_at desc, cs.id limit v_limit) x;
  else
    select coalesce(jsonb_agg(to_jsonb(x) order by x.submitted_at desc, x.id), '[]'::jsonb) into v_rows from (
      select h.id, 'supplies'::text as kind, h.stay_uid,
             nullif(split_part(btrim(coalesce(ev.guest_name, '')), ' ', 1), '') as guest_first,
             h.handed_at as submitted_at, public.staff_display_name_v1(h.handed_by) as by_name,
             (select count(*) from jsonb_array_elements(h.items) i where i -> 'short' = 'true'::jsonb or i -> 'done' = 'false'::jsonb)::int as issues,
             rv.reviewed_at, public.staff_display_name_v1(rv.reviewed_by) as reviewed_by_name,
             h.stay_uid as next_stay_uid, nullif(split_part(btrim(coalesce(ev.guest_name, '')), ' ', 1), '') as next_guest_first
        from public.supplies_handoffs h
        left join public.calendar_events ev on ev.property_id = h.property_id and ev.uid = h.stay_uid
        left join public.cleaning_report_reviews rv on rv.report_id = h.id and rv.reviewed_at >= h.handed_at  -- a re-saved hand-off is unreviewed again
       where h.property_id in (select p.id from public.properties p where public.current_staff_authorized('read_finance', p.id))
       order by h.handed_at desc, h.id limit v_limit) x;
  end if;
  return jsonb_build_object('ok', true, 'kind', p_kind, 'rows', v_rows);
end $$;
revoke all on function public.cleaning_reports_v1(text, integer) from public, anon, service_role;
grant execute on function public.cleaning_reports_v1(text, integer) to authenticated;
comment on function public.cleaning_reports_v1(text, integer) is 'r5: the latest cleaning (cleaning_sessions) or supplies (supplies_handoffs; p_kind laundry = supplies) reports, newest first, at most 100: {id, kind, stay_uid, guest_first, submitted_at, by_name, issues, reviewed_at, reviewed_by_name, next_stay_uid, next_guest_first}. next_stay_uid = the arriving stay the clean prepared (a hand-off: its own stay). owner/admin/finance.';

-- 4. one report -------------------------------------------------------------------------------------------------------------------------------------
create or replace function public.cleaning_report_v1(p_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_role text := public.r5_caller_role_v1();
  cs public.cleaning_sessions%rowtype; h public.supplies_handoffs%rowtype; rv public.cleaning_report_reviews%rowtype;
  v_uid text; v_guest text; v_sections jsonb; v_photos jsonb; v_meter_photos jsonb; v_meters jsonb; v_prefix text; v_next_uid text; v_next_guest text;
begin
  if auth.uid() is null or v_role is null or not public.staff_access_allowed(v_role, 'read_finance', null, null) then raise exception 'forbidden' using errcode = '42501'; end if;
  select * into cs from public.cleaning_sessions s where s.id = p_id and s.property_id is not null and public.current_staff_authorized('read_finance', s.property_id);
  if found then
    select e.uid, e.guest_name into v_uid, v_guest from public.calendar_events e
     where e.property_id = cs.property_id and e.status = 'confirmed' and cs.checkout_date is not null and e.checkout_date = cs.checkout_date
       and (cs.checkin_date is null or e.checkin_date = cs.checkin_date) order by e.checkin_date desc, e.uid limit 1;
    select n.uid, n.guest_name into v_next_uid, v_next_guest from public.r5_report_next_stay_v1(cs.property_id, cs.checkout_date, cs.cleaned_at, v_uid) n;
    select coalesce(jsonb_agg(jsonb_build_object(
             'name', coalesce(nullif(btrim(x.s ->> 'title'), ''), 'Checklist'),
             'done', (select count(*) from jsonb_array_elements(x.s -> 'items') i where i -> 'checked' = 'true'::jsonb),
             'total', jsonb_array_length(x.s -> 'items'),
             'issues', (select coalesce(jsonb_agg(jsonb_build_object('text', i ->> 'text', 'photo_path', null) order by o), '[]'::jsonb)
                          from jsonb_array_elements(x.s -> 'items') with ordinality t(i, o) where i -> 'checked' is distinct from 'true'::jsonb))
           order by x.ord), '[]'::jsonb)
      into v_sections
      from jsonb_array_elements(case when jsonb_typeof(cs.checklist_details) = 'array' then cs.checklist_details else '[]'::jsonb end) with ordinality x(s, ord)
     where jsonb_typeof(x.s) = 'object' and jsonb_typeof(x.s -> 'items') = 'array';
    -- photos still in storage (expire-cleaning-photos removes them once Drive holds them): the session folder <property>/<user>/<submission>/
    v_prefix := cs.property_id::text || '/' || coalesce(cs.submitted_by_user_id::text, '-') || '/' || cs.submission_id || '/';
    select coalesce(jsonb_agg(o.name order by o.created_at, o.name), '[]'::jsonb),
           coalesce(jsonb_agg(o.name order by o.created_at, o.name) filter (where o.name ~* 'meter'), '[]'::jsonb)
      into v_photos, v_meter_photos
      from (select ob.name, ob.created_at from storage.objects ob
             where cs.submitted_by_user_id is not null and ob.bucket_id = 'cleaning-photos' and left(ob.name, length(v_prefix)) = v_prefix
             order by ob.created_at, ob.name limit 80) o;
    select jsonb_build_object('power', m.electric_curr, 'water', m.water_curr, 'power_used', m.electric_delta, 'water_used', m.water_delta,
                              'flag', m.meter_flag, 'photo_paths', v_meter_photos)
      into v_meters from public.meter_readings m where m.session_id = cs.id order by m.recorded_at desc limit 1;
    select * into rv from public.cleaning_report_reviews r where r.report_id = cs.id;
    return jsonb_build_object('ok', true, 'report', jsonb_build_object(
      'id', cs.id, 'kind', 'cleaning', 'stay_uid', v_uid,
      'next_stay_uid', v_next_uid, 'next_guest_first', nullif(split_part(btrim(coalesce(v_next_guest, '')), ' ', 1), ''),
      'guest_first', nullif(split_part(btrim(coalesce(nullif(btrim(cs.last_guest_name), ''), v_guest, '')), ' ', 1), ''),
      'submitted_at', cs.cleaned_at,
      'by_name', coalesce(public.staff_display_name_v1(cs.submitted_by_user_id), nullif(btrim(cs.cleaner_name), '')),
      'cleaning_type', coalesce(cs.cleaning_type, 'turnover'), 'completion_pct', cs.completion_pct, 'is_complete', cs.is_complete,
      'incomplete_reasons', to_jsonb(cs.incomplete_reasons), 'notes', cs.notes, 'issues', coalesce(cs.issue_count, 0),
      'sections', v_sections,
      'meters', coalesce(v_meters, jsonb_build_object('power', null, 'water', null, 'photo_paths', v_meter_photos)),
      'photos', v_photos,
      'reviewed_at', rv.reviewed_at, 'reviewed_by_name', public.staff_display_name_v1(rv.reviewed_by),
      'email_sent_at', null, 'email_archived', cs.session_folder_id is not null));
  end if;

  select * into h from public.supplies_handoffs x where x.id = p_id and public.current_staff_authorized('read_finance', x.property_id);
  if found then
    select e.guest_name into v_guest from public.calendar_events e where e.property_id = h.property_id and e.uid = h.stay_uid;
    select * into rv from public.cleaning_report_reviews r where r.report_id = h.id and r.reviewed_at >= h.handed_at;  -- a re-save voids an older mark
    return jsonb_build_object('ok', true, 'report', jsonb_build_object(
      'id', h.id, 'kind', 'supplies', 'stay_uid', h.stay_uid,
      'next_stay_uid', h.stay_uid, 'next_guest_first', nullif(split_part(btrim(coalesce(v_guest, '')), ' ', 1), ''),
      'guest_first', nullif(split_part(btrim(coalesce(v_guest, '')), ' ', 1), ''),
      'submitted_at', h.handed_at, 'by_name', public.staff_display_name_v1(h.handed_by), 'notes', h.note,
      'issues', (select count(*) from jsonb_array_elements(h.items) i where i -> 'short' = 'true'::jsonb or i -> 'done' = 'false'::jsonb),
      'sections', jsonb_build_array(jsonb_build_object('name', 'Supplies',
         'done', (select count(*) from jsonb_array_elements(h.items) i where i -> 'done' is distinct from 'false'::jsonb and i -> 'short' is distinct from 'true'::jsonb),
         'total', jsonb_array_length(h.items),
         'issues', (select coalesce(jsonb_agg(jsonb_build_object('text', (i ->> 'name') || case when i -> 'short' = 'true'::jsonb then ' (short)' else ' (not packed)' end, 'photo_path', null) order by o), '[]'::jsonb)
                      from jsonb_array_elements(h.items) with ordinality t(i, o) where i -> 'short' = 'true'::jsonb or i -> 'done' = 'false'::jsonb))),
      'items', h.items,
      'meters', null, 'photos', '[]'::jsonb,
      'reviewed_at', rv.reviewed_at, 'reviewed_by_name', public.staff_display_name_v1(rv.reviewed_by),
      'email_sent_at', null));
  end if;
  raise exception 'report_not_found' using errcode = 'P0002';
end $$;
revoke all on function public.cleaning_report_v1(uuid) from public, anon, service_role;
grant execute on function public.cleaning_report_v1(uuid) to authenticated;
comment on function public.cleaning_report_v1(uuid) is 'r5: one cleaning or supplies report: sections (done/total/issues), meters, photo paths still in the cleaning-photos bucket, review mark. owner/admin/finance. email_sent_at is null (not recorded); email_archived = Drive archive stored.';

-- 5. the review mark --------------------------------------------------------------------------------------------------------------------------------
create or replace function public.cleaning_report_review_v1(p_id uuid)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_role text := public.r5_caller_role_v1(); v_kind text; v_prop uuid; v_handed timestamptz; rv public.cleaning_report_reviews%rowtype;
begin
  if auth.uid() is null or v_role is null or not public.staff_access_allowed(v_role, 'manage_operations', null, null) then raise exception 'forbidden' using errcode = '42501'; end if;
  select 'cleaning', s.property_id into v_kind, v_prop from public.cleaning_sessions s where s.id = p_id and s.property_id is not null and public.current_staff_authorized('manage_operations', s.property_id);
  if v_kind is null then
    select 'supplies', x.property_id, x.handed_at into v_kind, v_prop, v_handed from public.supplies_handoffs x where x.id = p_id and public.current_staff_authorized('manage_operations', x.property_id);
  end if;
  if v_kind is null then raise exception 'report_not_found' using errcode = 'P0002'; end if;
  insert into public.cleaning_report_reviews as r (report_id, kind, property_id, reviewed_by) values (p_id, v_kind, v_prop, auth.uid())
  on conflict (report_id) do update set reviewed_by = excluded.reviewed_by, reviewed_at = now()
   where v_handed is not null and r.reviewed_at < v_handed;  -- a mark older than the latest hand-off save is replaced
  select * into rv from public.cleaning_report_reviews r where r.report_id = p_id;
  return jsonb_build_object('ok', true, 'id', p_id, 'kind', v_kind, 'reviewed_at', rv.reviewed_at, 'reviewed_by_name', public.staff_display_name_v1(rv.reviewed_by));
end $$;
revoke all on function public.cleaning_report_review_v1(uuid) from public, anon, service_role;
grant execute on function public.cleaning_report_review_v1(uuid) to authenticated;
comment on function public.cleaning_report_review_v1(uuid) is 'r5: owner/admin mark a cleaning or supplies report reviewed, one shared mark for everybody (a second mark returns the first). It then leaves every admin''s Needs you.';
