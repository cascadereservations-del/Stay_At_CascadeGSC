-- Audit 22 Dec 2026 (Cascade Staff 3.9.2): five database faults. No screen changes and no row is rewritten.
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
--
--   1. Who is staying: "Remove from this stay" and "is staying too" off did not last, because staff_stay_people_v1 lists every companion the guest ever had.
--      New column stay_staying.left_out (companion ids a person left off this stay), kept by set_stay_staying_v1, read by staff_stay_people_v1.
--      A companion added after the names were saved still shows. The guest's own record is not touched. The answer also carries the list's version, so the
--      app can save the names of a stay that is neither current nor next (today it has no version for those and the save is refused).
--   2. Phone: Call and the booker's number used guests.phone before the number a person typed on the guest page. The typed number
--      (guest_profile_details.contact_number) now comes first in staff_guest_contact_v1 and staff_stay_people_v1.
--   3. Edit booking, Main guest: staff_booking_folio_v1 answered the name and phone of the booking form, so a saved change went back on screen. It now
--      answers the edited name and phone when there are any, and contact.version, so a second change is not refused as stale.
--   4. get_missed_cleanings had two versions, (uuid) and (uuid, integer default 14). A call with only p_property_id fits both and fails
--      (missed-cleaning-alert). The old (uuid) one is dropped; the other answers the same call.
--   5. Payment screenshots: every staff account with read_operations could open every file of the cleaning-photos bucket, payment proofs included.
--      Now owner, admin, finance (read_finance) and inspector (inspect_cleaning) read all, anyone else only the files they uploaded.
-- Bodies are patched on an anchor between md5 guards (55000, nothing changes, when a body is not the one this was cut from).
-- Rollback: supabase/rollbacks/20270129_audit_dec22_fixes.sql

alter table public.stay_staying add column if not exists left_out uuid[] not null default '{}';
comment on column public.stay_staying.left_out is 'audit Dec 22: guest_companions ids a person left off this stay (set_stay_staying_v1). staff_stay_people_v1 does not list them.';

create or replace function public.stay_left_out_v1(p_property uuid, p_uid text, p_names text, p_names_before text, p_left_before uuid[])
returns uuid[] language sql stable security definer set search_path = '' as $$
  with e as (select x.* from public.calendar_events x where x.property_id = p_property and x.uid = p_uid and x.status = 'confirmed' limit 1),
  c as (select k.id, lower(btrim(k.name)) as name from e join public.guest_companions k
          on k.property_id = p_property and k.guest_id = public.staff_stay_guest_id_v1(e.property_id, e.uid, e.linked_reservation_id, e.checkin_date, e.checkout_date)),
  n as (select ', ' || lower(regexp_replace(coalesce(p_names, ''), '\s*,\s*', ', ', 'g')) || ',' as now_)
  select case
    -- names cleared: the last person was taken off when one person was showing; with more showing it means "forget the typed names", and everyone is listed again
    when nullif(btrim(p_names), '') is null and
         (select count(*) from c where not (c.id = any (coalesce(p_left_before, '{}'))))
         + (select count(*) from unnest(string_to_array(coalesce(p_names_before, ''), ',')) t
             where btrim(t) <> '' and not exists (select 1 from c where c.name = lower(btrim(t)) or split_part(c.name, ' ', 1) = lower(btrim(t)))) > 1
      then '{}'::uuid[]
    -- on the list by full name, or by first name alone ("Rita" for Rita Santos)
    else coalesce((select array_agg(c.id order by c.id) from c, n where strpos(n.now_, ', ' || c.name || ',') = 0 and strpos(n.now_, ', ' || split_part(c.name, ' ', 1) || ',') = 0), '{}'::uuid[]) end;
$$;
revoke all on function public.stay_left_out_v1(uuid, text, text, text, uuid[]) from public, anon, authenticated, service_role;
comment on function public.stay_left_out_v1(uuid, text, text, text, uuid[]) is 'audit Dec 22: which companions of the stay''s guest are not on the names just saved. Internal: called only by set_stay_staying_v1.';

do $patch$
declare
  r record; v_src text; v_def text; v_md5 text;
begin
  for r in select * from (values
    ('public.set_stay_staying_v1(uuid,text,text,text,integer,text,text)', 'e47ddac0bacc01e10614e48d280125d3', '9cf4de09ca5f31efa3f70ac362dc8cb6',
$a$  insert into public.stay_staying_history(property_id, stay_uid, action, before_state, after_state, changed_by, reason, idempotency_key)
  values (p_property, p_uid, 'set',$a$,
$b$  update public.stay_staying s set left_out = public.stay_left_out_v1(p_property, p_uid, v_names, v_before ->> 'names', s.left_out)
   where s.property_id = p_property and s.stay_uid = p_uid returning * into v_row; -- audit Dec 22: who a person left off this stay
  insert into public.stay_staying_history(property_id, stay_uid, action, before_state, after_state, changed_by, reason, idempotency_key)
  values (p_property, p_uid, 'set',$b$),
    ('public.staff_stay_people_v1(text)', '4315b50d389c0ee39bd7ca0720c9d6a1', '397ba9b28bc61202da886acf835a85f3',
$a$where v_guest is not null and c.guest_id = v_guest and c.property_id = e.property_id),$a$,
$b$where v_guest is not null and c.guest_id = v_guest and c.property_id = e.property_id
       and not (c.id = any (coalesce(v_st.left_out, '{}'::uuid[])))), -- audit Dec 22: not the ones left off this stay$b$),
    ('public.staff_stay_people_v1(text)', '397ba9b28bc61202da886acf835a85f3', '4aacacd7b46f78c035e627780a803605',
$a$coalesce(nullif(btrim(g.phone_e164), ''), nullif(btrim(g.phone), ''), nullif(btrim(d.contact_number), ''), nullif(btrim(e.guest_phone), ''))$a$,
$b$coalesce(nullif(btrim(d.contact_number), ''), nullif(btrim(g.phone_e164), ''), nullif(btrim(g.phone), ''), nullif(btrim(e.guest_phone), ''))$b$),
    ('public.staff_stay_people_v1(text)', '4aacacd7b46f78c035e627780a803605', '32666b49c902e315598d4304744ee50d',
$a$    'count', v_st.guest_count,$a$,
$b$    'count', v_st.guest_count, 'version', coalesce(v_st.version, 0),$b$),
    ('public.staff_guest_contact_v1(uuid)', '9a4f24ac5d48e4ae0c68e4967aa18710', 'bbe44998bbd707dbc80f5b4e1491b030',
$a$coalesce(nullif(btrim(g.phone_e164), ''), nullif(btrim(g.phone), ''), nullif(btrim(d.contact_number), ''))$a$,
$b$coalesce(nullif(btrim(d.contact_number), ''), nullif(btrim(g.phone_e164), ''), nullif(btrim(g.phone), ''))$b$),
    ('public.staff_booking_folio_v1(uuid,uuid,text)', '26365ab47ff583a8d93e86b6ee6bdcd1', 'f91c8f6b56adc936e4827098f704964e',
$a$'guest_id', b.guest_id, 'guest_name', b.guest_name,$a$,
$b$'guest_id', b.guest_id, 'guest_name', coalesce((select nullif(btrim(d.display_name), '') from public.guest_profile_details d where d.guest_id = b.guest_id), b.guest_name),$b$),
    ('public.staff_booking_folio_v1(uuid,uuid,text)', 'f91c8f6b56adc936e4827098f704964e', 'a1938dc312bf96b4760bc8267514187c',
$a$'contact', jsonb_build_object('phone', b.guest_phone, 'email', b.guest_email),$a$,
$b$'contact', jsonb_build_object('phone', coalesce((select nullif(btrim(d.contact_number), '') from public.guest_profile_details d where d.guest_id = b.guest_id), b.guest_phone),
                 'email', b.guest_email, 'version', (select d.version from public.guest_profile_details d where d.guest_id = b.guest_id)),$b$)
  ) as t(fn, md5_from, md5_to, anchor, body) loop
    select replace(p.prosrc, chr(13), ''), pg_get_functiondef(p.oid) into v_src, v_def from pg_proc p where p.oid = to_regprocedure(r.fn);
    v_md5 := md5(v_src);
    continue when v_md5 = (select x from (values ('public.set_stay_staying_v1(uuid,text,text,text,integer,text,text)', '9cf4de09ca5f31efa3f70ac362dc8cb6'), ('public.staff_stay_people_v1(text)', '32666b49c902e315598d4304744ee50d'),
      ('public.staff_guest_contact_v1(uuid)', 'bbe44998bbd707dbc80f5b4e1491b030'), ('public.staff_booking_folio_v1(uuid,uuid,text)', 'a1938dc312bf96b4760bc8267514187c')) z(f, x) where z.f = r.fn); -- already applied
    if v_md5 is distinct from r.md5_from then
      raise exception 'audit dec22: % is not a known body (md5 %): re-cut it from the live body', r.fn, coalesce(v_md5, 'missing') using errcode = '55000';
    end if;
    v_def := replace(v_def, chr(13), '');
    if (length(v_def) - length(replace(v_def, r.anchor, ''))) <> length(r.anchor) then
      raise exception 'audit dec22: the anchor is not in % exactly once', r.fn using errcode = '55000';
    end if;
    execute replace(v_def, r.anchor, r.body);
    select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.oid = to_regprocedure(r.fn);
    if v_md5 is distinct from r.md5_to then
      raise exception 'audit dec22: % did not come out as reviewed (md5 %)', r.fn, v_md5 using errcode = '55000';
    end if;
  end loop;
end $patch$;

do $drop$
declare v text;
begin
  if to_regprocedure('public.get_missed_cleanings(uuid,integer)') is null then
    raise exception 'audit dec22: get_missed_cleanings(uuid, integer) is missing, so the old one is kept' using errcode = '55000';
  end if;
  select md5(replace(p.prosrc, chr(13), '')) into v from pg_proc p where p.oid = to_regprocedure('public.get_missed_cleanings(uuid)');
  if v is not null and v <> 'a313ac7f45ab254db7314098021f16c0' then
    raise exception 'audit dec22: get_missed_cleanings(uuid) is not the known body (md5 %)', v using errcode = '55000';
  end if;
  drop function if exists public.get_missed_cleanings(uuid);
end $drop$;

alter policy cleaning_photos_ops_read on storage.objects using (
  bucket_id = 'cleaning-photos'
  and public.current_staff_authorized('read_operations', public.try_uuid((storage.foldername(name))[1]))
  and ((storage.foldername(name))[2] = (select auth.uid())::text
       or public.current_staff_authorized('read_finance', public.try_uuid((storage.foldername(name))[1]))
       or public.current_staff_authorized('inspect_cleaning', public.try_uuid((storage.foldername(name))[1])))
);
