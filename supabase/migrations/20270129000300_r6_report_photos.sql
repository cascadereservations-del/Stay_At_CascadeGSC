-- r6 set A (Cascade Staff 3.9.3, round 6, owner approval 2026-12-22 "Build both"): every photo of a cleaning report, by group, and why a report is incomplete.
-- Contract: release-r6/setA-contract.md (admin thread, 22 Dec 2026). No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
--
-- Before: cleaning_report_v1 listed every file in the session's photo folder, so retakes and double uploads after a slow connection counted too (a review saw
--   22 photos sent and 24 in the folder), nothing said which photo was what, the cleaner's notes came as one block of text, an incomplete report gave its reasons
--   as codes, and after 6 months (photos moved to Drive) the screen showed no photos and no link. staff_pay_history_v1 (PR 124) listed every line of a waiting request.
-- After:
--   cleaning_sessions.photo_manifest  new nullable jsonb, written by submit-cleaning at submit: {v, expected, sent, groups: [{key, name, expected, photos: [{path, label}],
--                                     missing: [label]}]}. Each path once. Older reports have none.
--   cleaning_report_v1(uuid)          a cleaning report also returns photo_groups (only when the report has a photo list), photos_expected, photos_sent, incomplete
--                                     (plain lines, [] when complete), notes (now [{text, urgent}], urgent first), notes_text (the old notes text), in_drive, drive_url.
--                                     With a photo list, photos and meters.photo_paths are that list's paths still in storage (no retakes, no doubles).
--                                     Every other key as before. A supplies report is unchanged.
--   cleaning_reports_v1(text, int)    each cleaning row also has photo_count, missing_count, incomplete, in_drive. Supplies rows as before.
--   r6_report_photos_v1(...)          internal: the report's photo paths still in the cleaning-photos bucket. No grant.
--   r6_report_reason_line_v1(text)    internal: one incomplete_reasons code in plain words. No grant.
--   staff_pay_history_v1(date)        re-created: in the open list, a clean line whose report has no fee (fee_amount = 0, PR 126) is left out. Everything else as PR 124.
-- Each function is re-created only over the body it was reviewed against (the r5 body, PR 124's, or this file's own): any other body stops the file.
-- Rollback: supabase/rollbacks/20270129_r6_report_photos.sql

do $g$
declare v_md5 text;
begin
  if to_regclass('public.cleaning_sessions') is null or to_regprocedure('public.r5_caller_role_v1()') is null
     or to_regprocedure('public.r5_report_next_stay_v1(uuid,date,timestamp with time zone,text)') is null
     or to_regclass('public.staff_pay_requests') is null or to_regprocedure('public.current_staff_authorized(text,uuid)') is null
     or not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'cleaning_sessions' and column_name = 'fee_amount') then
    raise exception 'r6 report photos: apply the r5 reports release and the pay tables first' using errcode = '55000';
  end if;
  select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.oid = to_regprocedure('public.cleaning_report_v1(uuid)');
  if v_md5 is distinct from '9fe5e5abd1c08f4f1e8d44cb061f469f' and v_md5 is distinct from 'e5008e853dffeeaa09d9cf11d632835f' then
    raise exception 'r6 report photos: cleaning_report_v1 is not a known body (md5 %): re-cut this file from the live body', coalesce(v_md5, 'missing') using errcode = '55000';
  end if;
  select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.oid = to_regprocedure('public.cleaning_reports_v1(text,integer)');
  if v_md5 is distinct from '91d4ca07e06e0774ecca042f74924da4' and v_md5 is distinct from 'c36c850ed5921b54013e05ea1bb0d6a5' then
    raise exception 'r6 report photos: cleaning_reports_v1 is not a known body (md5 %): re-cut this file from the live body', coalesce(v_md5, 'missing') using errcode = '55000';
  end if;
end $g$;

-- staff_pay_history_v1 comes from PR 124, which is not in this branch's chain: it may be absent (then it is created here). Looked up by name, so the
-- repo's md5 simulator (scripts/recovery/md5-guards.mjs), which cannot see PR 124 from this branch, does not count it as missing; the run-time check is the same.
do $g2$
declare v_md5 text;
begin
  if to_regprocedure('public.staff_pay_history_v1(date)') is not null then
    select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname = 'staff_pay_history_v1';
    if v_md5 not in ('687e4299806a6980cb8053b3171f7187', '85404cd944ad8430f59f6f2f79d1a116') then
      raise exception 'r6 report photos: staff_pay_history_v1 is not a known body (md5 %): re-cut this file from the live body', v_md5 using errcode = '55000';
    end if;
  end if;
end $g2$;

-- 1. the photo list saved at submit ----------------------------------------------------------------------------------------------------------------------
alter table public.cleaning_sessions add column if not exists photo_manifest jsonb;
alter table public.cleaning_sessions drop constraint if exists cleaning_sessions_photo_manifest_is_object;
alter table public.cleaning_sessions add constraint cleaning_sessions_photo_manifest_is_object
  check (photo_manifest is null or jsonb_typeof(photo_manifest) = 'object');
comment on column public.cleaning_sessions.photo_manifest is
  'r6: the photos sent with this report, saved by submit-cleaning at submit: {v, expected, sent, groups: [{key, name, expected, photos: [{path, label}], missing: [label]}]}. Each cleaning-photos path once. null = sent before r6 (the report then lists the photo folder).';

-- 2. internal helpers -----------------------------------------------------------------------------------------------------------------------------------
-- The report's photos still in the cleaning-photos bucket: with a photo list, its paths in its order; without, the session folder (as r5, at most 80).
create or replace function public.r6_report_photos_v1(p_property_id uuid, p_user_id uuid, p_submission_id text, p_manifest jsonb)
returns jsonb language sql stable security definer set search_path = '' as $$
  with m as (
    select ph ->> 'path' as path, g ->> 'key' as gkey, gord, pord
      from jsonb_array_elements(case when jsonb_typeof(p_manifest -> 'groups') = 'array' then p_manifest -> 'groups' else '[]'::jsonb end) with ordinality gg(g, gord)
     cross join lateral jsonb_array_elements(case when jsonb_typeof(g -> 'photos') = 'array' then g -> 'photos' else '[]'::jsonb end) with ordinality pp(ph, pord)
  ), listed as (
    select m.path, m.gkey = 'meters' as is_meter, row_number() over (order by m.gord, m.pord) as ord
      from m where exists (select 1 from storage.objects ob where ob.bucket_id = 'cleaning-photos' and ob.name = m.path)
  ), folder as (
    select ob.name as path, ob.name ~* 'meter' as is_meter, row_number() over (order by ob.created_at, ob.name) as ord
      from storage.objects ob
     where p_manifest is null and p_user_id is not null and ob.bucket_id = 'cleaning-photos'
       and left(ob.name, length(p_property_id::text || '/' || p_user_id::text || '/' || p_submission_id || '/')) = p_property_id::text || '/' || p_user_id::text || '/' || p_submission_id || '/'
     order by ob.created_at, ob.name limit 80
  ), x as (select * from listed union all select * from folder)
  select jsonb_build_object('paths', coalesce(jsonb_agg(x.path order by x.ord), '[]'::jsonb),
                            'meter_paths', coalesce(jsonb_agg(x.path order by x.ord) filter (where x.is_meter), '[]'::jsonb))
    from x;
$$;
revoke all on function public.r6_report_photos_v1(uuid, uuid, text, jsonb) from public, anon, authenticated, service_role;
comment on function public.r6_report_photos_v1(uuid, uuid, text, jsonb) is 'r6 (internal): a cleaning report''s photo paths still in the cleaning-photos bucket ({paths, meter_paths}): the saved photo list when there is one, else the session folder.';

create or replace function public.r6_report_reason_line_v1(p_code text)
returns text language sql immutable set search_path = '' as $$
  select case
    when p_code ~ '^(midstay_)?preclean_short_[0-9]+_of_[0-9]+$' then regexp_replace(p_code, '^.*_([0-9]+)_of_([0-9]+)$', '\1 of \2 before-cleaning photos')
    when p_code ~ '^(midstay_)?afterclean_short_[0-9]+_of_[0-9]+$' then regexp_replace(p_code, '^.*_([0-9]+)_of_([0-9]+)$', '\1 of \2 after-cleaning photos')
    when p_code ~ '^emergency_photos_short_[0-9]+_of_[0-9]+$' then regexp_replace(p_code, '^.*_([0-9]+)_of_([0-9]+)$', '\1 of \2 photos')
    when p_code = 'emergency_no_issue_note' then 'No note on what went wrong'
    when p_code ~ '^meter_photos_skipped_declared_[0-9]+_of_2$' then 'Meter photos skipped by the cleaner'
    when p_code = 'meter_photos_0_of_2' then 'No meter photos'
    when p_code ~ '^meter_photos_[0-9]+_of_2$' then regexp_replace(p_code, '^meter_photos_([0-9]+)_of_2$', '\1 of 2 meter photos')
    when p_code = 'meter_skip_consecutive_not_permitted' then 'Meter photos skipped two stays in a row'
    when p_code = 'electric_reading_missing' then 'No electric meter reading'
    when p_code = 'water_reading_missing' then 'No water meter reading'
    else initcap(left(replace(btrim(coalesce(p_code, '')), '_', ' '), 1)) || substr(replace(btrim(coalesce(p_code, '')), '_', ' '), 2)
  end;
$$;
revoke all on function public.r6_report_reason_line_v1(text) from public, anon, authenticated, service_role;
comment on function public.r6_report_reason_line_v1(text) is 'r6 (internal): one cleaning_sessions.incomplete_reasons code in plain words (e.g. meter_photos_1_of_2 -> "1 of 2 meter photos").';

-- 3. the list -------------------------------------------------------------------------------------------------------------------------------------------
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
             nx.uid as next_stay_uid, nullif(split_part(btrim(coalesce(nx.guest_name, '')), ' ', 1), '') as next_guest_first,
             ps.sent as photo_count, ps.missing as missing_count,
             coalesce(cs.is_complete is false or ps.missing > 0 or ps.sent < ps.expected, false) as incomplete,
             ((cs.session_folder_id is not null or cs.session_folder_url is not null or cs.drive_files is not null) and coalesce(ps.sent, 0) > 0
              and jsonb_array_length(public.r6_report_photos_v1(cs.property_id, cs.submitted_by_user_id, cs.submission_id, cs.photo_manifest) -> 'paths') = 0) as in_drive
        from public.cleaning_sessions cs
        left join lateral (select e.uid, e.guest_name from public.calendar_events e
                            where e.property_id = cs.property_id and e.status = 'confirmed' and cs.checkout_date is not null and e.checkout_date = cs.checkout_date
                              and (cs.checkin_date is null or e.checkin_date = cs.checkin_date)
                            order by e.checkin_date desc, e.uid limit 1) ev on true
        left join lateral (select n.uid, n.guest_name from public.r5_report_next_stay_v1(cs.property_id, cs.checkout_date, cs.cleaned_at, ev.uid) n) nx on true
        left join lateral (select case when jsonb_typeof(cs.photo_manifest -> 'sent') = 'number' then (cs.photo_manifest ->> 'sent')::int else cs.total_photo_count end as sent,
                                  case when jsonb_typeof(cs.photo_manifest -> 'expected') = 'number' then (cs.photo_manifest ->> 'expected')::int end as expected,
                                  coalesce((select sum(jsonb_array_length(g -> 'missing'))::int from jsonb_array_elements(case when jsonb_typeof(cs.photo_manifest -> 'groups') = 'array' then cs.photo_manifest -> 'groups' else '[]'::jsonb end) g
                                             where jsonb_typeof(g -> 'missing') = 'array'), 0) as missing) ps on true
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
comment on function public.cleaning_reports_v1(text, integer) is 'r5, r6: the latest cleaning (cleaning_sessions) or supplies (supplies_handoffs; p_kind laundry = supplies) reports, newest first, at most 100: {id, kind, stay_uid, guest_first, submitted_at, by_name, issues, reviewed_at, reviewed_by_name, next_stay_uid, next_guest_first}; a cleaning row also {photo_count (sent; null = not known), missing_count, incomplete, in_drive}. owner/admin/finance.';

-- 4. one report -----------------------------------------------------------------------------------------------------------------------------------------
create or replace function public.cleaning_report_v1(p_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_role text := public.r5_caller_role_v1();
  cs public.cleaning_sessions%rowtype; h public.supplies_handoffs%rowtype; rv public.cleaning_report_reviews%rowtype;
  v_uid text; v_guest text; v_sections jsonb; v_photos jsonb; v_meter_photos jsonb; v_meters jsonb; v_next_uid text; v_next_guest text;
  v_man jsonb; v_store jsonb; v_expected int; v_sent int; v_lines text[] := '{}'; v_unticked text[]; v_notes jsonb; v_report jsonb; v_drive_url text;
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

    -- r6: the saved photo list (reports sent after r6), else the session folder as before
    v_man := case when jsonb_typeof(cs.photo_manifest -> 'groups') = 'array' then cs.photo_manifest end;
    v_store := public.r6_report_photos_v1(cs.property_id, cs.submitted_by_user_id, cs.submission_id, v_man);
    v_photos := v_store -> 'paths';
    v_meter_photos := v_store -> 'meter_paths';
    v_expected := case when jsonb_typeof(v_man -> 'expected') = 'number' then (v_man ->> 'expected')::int end;
    v_sent := case when jsonb_typeof(v_man -> 'sent') = 'number' then (v_man ->> 'sent')::int else cs.total_photo_count end;

    select jsonb_build_object('power', m.electric_curr, 'water', m.water_curr, 'power_used', m.electric_delta, 'water_used', m.water_delta,
                              'flag', m.meter_flag, 'photo_paths', v_meter_photos)
      into v_meters from public.meter_readings m where m.session_id = cs.id order by m.recorded_at desc limit 1;
    select * into rv from public.cleaning_report_reviews r where r.report_id = cs.id;

    -- r6: why the report is incomplete, in plain words: the reasons saved at submit, then the photos that never came
    select coalesce(array_agg(public.r6_report_reason_line_v1(r.code) order by r.ord), '{}') into v_lines
      from unnest(coalesce(cs.incomplete_reasons, '{}'::text[])) with ordinality r(code, ord)
     where btrim(coalesce(r.code, '')) <> ''
       -- with a photo list, the photo counts are said once, from the list (which photo, and sent against expected)
       and (v_man is null or r.code !~ '^((midstay_)?(pre|after)clean_short|emergency_photos_short|meter_photos)_[0-9]+_of_[0-9]+$');
    if v_man is not null then
      v_lines := v_lines || coalesce((select array_agg('No ' || lower(ms) || ' photo' order by gord, mord)
                                        from jsonb_array_elements(v_man -> 'groups') with ordinality gg(g, gord)
                                       cross join lateral jsonb_array_elements_text(case when g ->> 'key' = 'meters' and jsonb_typeof(g -> 'missing') = 'array' then g -> 'missing' else '[]'::jsonb end) with ordinality mm(ms, mord)), '{}');
      if v_sent < v_expected then v_lines := v_lines || format('%s photos sent, %s expected', v_sent, v_expected); end if;
    end if;
    -- unticked checklist items, only on an incomplete report (a weekly item or a Confirm & Leave answer is not a missed tick)
    if cardinality(v_lines) > 0 or cs.is_complete is false then
      select coalesce(array_agg(format('%s checklist item%s not ticked in %s', s.n, case when s.n > 1 then 's' else '' end, s.name) order by s.ord), '{}') into v_unticked
        from (select coalesce(nullif(btrim(x.s ->> 'title'), ''), 'the checklist') as name, x.ord,
                     (select count(*) from jsonb_array_elements(x.s -> 'items') i where i -> 'checked' is distinct from 'true'::jsonb) as n
                from jsonb_array_elements(case when jsonb_typeof(cs.checklist_details) = 'array' then cs.checklist_details else '[]'::jsonb end) with ordinality x(s, ord)
               where jsonb_typeof(x.s) = 'object' and jsonb_typeof(x.s -> 'items') = 'array'
                 and coalesce(x.s ->> 'title', '') !~* '^\s*(weekly|confirm)') s
       where s.n > 0;
      v_lines := v_lines || v_unticked;
    end if;

    -- r6: the cleaner's notes as lines ("[section]: [URGENT] text", as submit-cleaning saves them), urgent first; the stay dates line is not a note
    select coalesce(jsonb_agg(jsonb_build_object('text', n.txt, 'urgent', n.urgent) order by n.urgent desc, n.ord), '[]'::jsonb) into v_notes
      from (select btrim(regexp_replace(regexp_replace(l.line, '^\[[^\]]*\]:\s*', ''), '^\[URGENT\]\s*', '')) as txt,
                   l.line ~ '^(\[[^\]]*\]:\s*)?\[URGENT\]' as urgent, l.ord
              from regexp_split_to_table(coalesce(cs.notes, ''), E'\n') with ordinality l(line, ord)
             where l.line !~* '^\[stay dates\]:') n
     where n.txt <> '';

    v_drive_url := coalesce(nullif(btrim(cs.session_folder_url), ''),
                            case when cs.session_folder_id ~ '^[A-Za-z0-9_-]{10,}$' then 'https://drive.google.com/drive/folders/' || cs.session_folder_id end);

    v_report := jsonb_build_object(
      'id', cs.id, 'kind', 'cleaning', 'stay_uid', v_uid,
      'next_stay_uid', v_next_uid, 'next_guest_first', nullif(split_part(btrim(coalesce(v_next_guest, '')), ' ', 1), ''),
      'guest_first', nullif(split_part(btrim(coalesce(nullif(btrim(cs.last_guest_name), ''), v_guest, '')), ' ', 1), ''),
      'submitted_at', cs.cleaned_at,
      'by_name', coalesce(public.staff_display_name_v1(cs.submitted_by_user_id), nullif(btrim(cs.cleaner_name), '')),
      'cleaning_type', coalesce(cs.cleaning_type, 'turnover'), 'completion_pct', cs.completion_pct, 'is_complete', cs.is_complete,
      'incomplete_reasons', to_jsonb(cs.incomplete_reasons), 'notes', v_notes, 'notes_text', cs.notes, 'issues', coalesce(cs.issue_count, 0),
      'sections', v_sections,
      'meters', coalesce(v_meters, jsonb_build_object('power', null, 'water', null, 'photo_paths', v_meter_photos)),
      'photos', v_photos,
      'photos_expected', v_expected, 'photos_sent', v_sent, 'incomplete', to_jsonb(v_lines),
      'in_drive', (cs.session_folder_id is not null or cs.session_folder_url is not null or cs.drive_files is not null) and coalesce(v_sent, 0) > 0 and jsonb_array_length(v_photos) = 0,
      'drive_url', v_drive_url,
      'reviewed_at', rv.reviewed_at, 'reviewed_by_name', public.staff_display_name_v1(rv.reviewed_by),
      'email_sent_at', null, 'email_archived', cs.session_folder_id is not null);
    if v_man is not null then v_report := v_report || jsonb_build_object('photo_groups', v_man -> 'groups'); end if;
    return jsonb_build_object('ok', true, 'report', v_report);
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
comment on function public.cleaning_report_v1(uuid) is 'r5, r6: one cleaning or supplies report: sections (done/total/issues), meters, photo paths still in the cleaning-photos bucket, review mark. A cleaning report also: photo_groups (reports with a saved photo list: [{key, name, expected, photos: [{path, label}], missing: [label]}]), photos_expected, photos_sent, incomplete (plain lines, [] when complete), notes [{text, urgent}] urgent first, notes_text, in_drive, drive_url. owner/admin/finance.';

-- 5. pay history: a report with no fee is not open work -------------------------------------------------------------------------------------------------
create or replace function public.staff_pay_history_v1(p_month date default null) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  c_prop constant uuid := '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
  v_m0 date; v_m1 date; v_paid jsonb; v_open jsonb;
begin
  if auth.uid() is null or not public.current_staff_authorized('approve_payment', c_prop) then
    return jsonb_build_object('ok', false, 'reason', 'not_authorized');
  end if;
  v_m0 := date_trunc('month', coalesce(p_month, (now() at time zone 'Asia/Manila')::date))::date;
  v_m1 := (v_m0 + interval '1 month')::date;

  with q as (
    select r.*, (r.status in ('requested', 'paying')) is_open
      from public.staff_pay_requests r
     where r.property_id = c_prop
       and (r.status in ('requested', 'paying')
            or (r.status = 'paid' and r.paid_at >= (v_m0::timestamp at time zone 'Asia/Manila') and r.paid_at < (v_m1::timestamp at time zone 'Asia/Manila')))
  ), j as (
    select q.is_open, q.created_at, q.paid_at, jsonb_build_object(
      'id', q.id, 'ref', q.ref, 'status', q.status, 'payee_name', q.payee_name, 'total', q.total_amount, 'created_at', q.created_at,
      'paying_by_name', q.paying_by_name, 'paying_by_user_id', case when q.status = 'paying' then q.paying_by_user_id end, 'paying_at', q.paying_at,
      'sent_said_at', q.sent_said_at, 'paid_at', q.paid_at, 'paid_by_name', q.paid_by_name,
      'has_proof', q.proof_file_unique_id is not null, 'bank_reference', q.proof_reference,
      'proof_path', coalesce(q.proof_path, case when q.proof_file_unique_id like 'web:%' then q.proof_file_id end),
      'has_qr', exists (select 1 from public.staff_details d where d.user_id = q.payee_user_id and d.payout_qrph is not null),
      'lines', (select coalesce(jsonb_agg(jsonb_strip_nulls(jsonb_build_object('kind', l ->> 'kind', 'date', l ->> 'date', 'type', l ->> 'type',
                                 'description', l ->> 'description', 'amount', l -> 'amount', 'transport', l -> 'transport', 'guest', l ->> 'guest',
                                 'checkout_date', l ->> 'checkout_date',
                                 'receipt_path', case when l ->> 'kind' = 'claim' and (l ->> 'claim_id') ~ '^[0-9a-fA-F-]{36}$'
                                                      then (select c.receipt_path from public.cleaning_expense_claims c where c.id = (l ->> 'claim_id')::uuid) end))
                                 order by l ->> 'date'), '[]'::jsonb)
                  from jsonb_array_elements(q.lines) l
                 -- r6 (one fee per stay, PR 126): in a waiting request, a clean line whose report has no fee is not open work
                 where not (q.is_open and l ->> 'kind' = 'clean' and (l ->> 'session_id') ~ '^[0-9a-fA-F-]{36}$'
                            and exists (select 1 from public.cleaning_sessions cs where cs.id = (l ->> 'session_id')::uuid and cs.fee_amount = 0)))) row
      from q
  )
  select coalesce(jsonb_agg(j.row order by j.paid_at desc) filter (where not j.is_open), '[]'::jsonb),
         coalesce(jsonb_agg(j.row order by j.created_at desc) filter (where j.is_open), '[]'::jsonb)
    into v_paid, v_open
    from j;

  return jsonb_build_object('ok', true, 'month', v_m0, 'requests', v_paid, 'open', v_open);
end $$;

revoke all on function public.staff_pay_history_v1(date) from public, anon;
grant execute on function public.staff_pay_history_v1(date) to authenticated;
comment on function public.staff_pay_history_v1(date) is
  'r6 (Staff 3.9.3, Pay and expenses): approve_payment (owner, admin, finance) only, Cascade property. {ok, month, requests: the requests paid in that Manila month (paid_at, newest first), open: the requests still waiting (any month)}, each row in the shape of staff_pay_admin_list_v1 plus proof_path and, per line, transport and receipt_path. In the open list a clean line whose report has fee_amount 0 (one fee per stay) is left out. Read only. Refusal {ok:false, reason:not_authorized}.';

notify pgrst, 'reload schema';
