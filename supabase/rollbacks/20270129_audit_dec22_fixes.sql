-- Rollback of 20270129000100_audit_dec22_fixes.sql. Puts back the four bodies, the old get_missed_cleanings(uuid) with its grants (the call with only
-- p_property_id fails again) and the wide cleaning-photos read rule; drops stay_left_out_v1 and stay_staying.left_out (DATA LOSS: people left off a stay
-- are listed again). One transaction: a refusal (55000) changes nothing.
begin;
do $patch$
declare r record; v_def text; v_md5 text;
begin
  for r in select * from (values
    ('public.staff_booking_folio_v1(uuid,uuid,text)', 'a1938dc312bf96b4760bc8267514187c', 'f91c8f6b56adc936e4827098f704964e',
$a$'contact', jsonb_build_object('phone', coalesce((select nullif(btrim(d.contact_number), '') from public.guest_profile_details d where d.guest_id = b.guest_id), b.guest_phone),
                 'email', b.guest_email, 'version', (select d.version from public.guest_profile_details d where d.guest_id = b.guest_id)),$a$,
$b$'contact', jsonb_build_object('phone', b.guest_phone, 'email', b.guest_email),$b$),
    ('public.staff_booking_folio_v1(uuid,uuid,text)', 'f91c8f6b56adc936e4827098f704964e', '26365ab47ff583a8d93e86b6ee6bdcd1',
$a$'guest_id', b.guest_id, 'guest_name', coalesce((select nullif(btrim(d.display_name), '') from public.guest_profile_details d where d.guest_id = b.guest_id), b.guest_name),$a$,
$b$'guest_id', b.guest_id, 'guest_name', b.guest_name,$b$),
    ('public.staff_guest_contact_v1(uuid)', 'bbe44998bbd707dbc80f5b4e1491b030', '9a4f24ac5d48e4ae0c68e4967aa18710',
$a$coalesce(nullif(btrim(d.contact_number), ''), nullif(btrim(g.phone_e164), ''), nullif(btrim(g.phone), ''))$a$,
$b$coalesce(nullif(btrim(g.phone_e164), ''), nullif(btrim(g.phone), ''), nullif(btrim(d.contact_number), ''))$b$),
    ('public.staff_stay_people_v1(text)', '32666b49c902e315598d4304744ee50d', '4aacacd7b46f78c035e627780a803605',
$a$    'count', v_st.guest_count, 'version', coalesce(v_st.version, 0),$a$,
$b$    'count', v_st.guest_count,$b$),
    ('public.staff_stay_people_v1(text)', '4aacacd7b46f78c035e627780a803605', '397ba9b28bc61202da886acf835a85f3',
$a$coalesce(nullif(btrim(d.contact_number), ''), nullif(btrim(g.phone_e164), ''), nullif(btrim(g.phone), ''), nullif(btrim(e.guest_phone), ''))$a$,
$b$coalesce(nullif(btrim(g.phone_e164), ''), nullif(btrim(g.phone), ''), nullif(btrim(d.contact_number), ''), nullif(btrim(e.guest_phone), ''))$b$),
    ('public.staff_stay_people_v1(text)', '397ba9b28bc61202da886acf835a85f3', '4315b50d389c0ee39bd7ca0720c9d6a1',
$a$where v_guest is not null and c.guest_id = v_guest and c.property_id = e.property_id
       and not (c.id = any (coalesce(v_st.left_out, '{}'::uuid[])))), -- audit Dec 22: not the ones left off this stay$a$,
$b$where v_guest is not null and c.guest_id = v_guest and c.property_id = e.property_id),$b$),
    ('public.set_stay_staying_v1(uuid,text,text,text,integer,text,text)', '9cf4de09ca5f31efa3f70ac362dc8cb6', 'e47ddac0bacc01e10614e48d280125d3',
$a$  update public.stay_staying s set left_out = public.stay_left_out_v1(p_property, p_uid, v_names, v_before ->> 'names', s.left_out)
   where s.property_id = p_property and s.stay_uid = p_uid returning * into v_row; -- audit Dec 22: who a person left off this stay
  insert into public.stay_staying_history(property_id, stay_uid, action, before_state, after_state, changed_by, reason, idempotency_key)
  values (p_property, p_uid, 'set',$a$,
$b$  insert into public.stay_staying_history(property_id, stay_uid, action, before_state, after_state, changed_by, reason, idempotency_key)
  values (p_property, p_uid, 'set',$b$)
  ) as t(fn, md5_from, md5_to, anchor, body) loop
    select md5(replace(p.prosrc, chr(13), '')), replace(pg_get_functiondef(p.oid), chr(13), '') into v_md5, v_def from pg_proc p where p.oid = to_regprocedure(r.fn);
    if v_md5 is distinct from r.md5_from then raise exception 'audit dec22 rollback: % is not this release''s body (md5 %)', r.fn, coalesce(v_md5, 'missing') using errcode = '55000'; end if;
    execute replace(v_def, r.anchor, r.body);
    select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.oid = to_regprocedure(r.fn);
    if v_md5 is distinct from r.md5_to then raise exception 'audit dec22 rollback: % did not come back as it was (md5 %)', r.fn, v_md5 using errcode = '55000'; end if;
  end loop;
end $patch$;
drop function if exists public.stay_left_out_v1(uuid, text, text, text, uuid[]);
alter table public.stay_staying drop column if exists left_out;

CREATE OR REPLACE FUNCTION public.get_missed_cleanings(p_property_id uuid DEFAULT NULL::uuid)
 RETURNS TABLE(confirmation_code text, guest_name text, checkin_date date, checkout_date date, reservation_status text)
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
DECLARE
  v_yesterday date;
  v_prop_id   uuid;
BEGIN
  -- 00:00 UTC cron = 08:00 Manila; yesterday Manila = CURRENT_DATE - 1 (UTC)
  v_yesterday := CURRENT_DATE - 1;
  v_prop_id   := COALESCE(p_property_id, (SELECT id FROM public.properties LIMIT 1));

  RETURN QUERY
  SELECT
    ar.confirmation_code,
    ar.guest_name,
    ar.checkin_date,
    ar.checkout_date,
    ar.status
  FROM public.airbnb_reservations ar
  WHERE ar.property_id = v_prop_id
    AND ar.checkout_date = v_yesterday
    AND ar.status NOT IN ('cancelled', 'inquiry', 'request')
    AND NOT EXISTS (
      SELECT 1
      FROM public.cleaning_sessions cs
      WHERE cs.property_id = v_prop_id
        AND (
          cs.checkout_date = ar.checkout_date
          OR cs.cleaned_at::date = v_yesterday
        )
    );
END;
$function$;
grant execute on function public.get_missed_cleanings(uuid) to anon, authenticated, service_role;

alter policy cleaning_photos_ops_read on storage.objects using (
  bucket_id = 'cleaning-photos'
  and public.current_staff_authorized('read_operations', public.try_uuid((storage.foldername(name))[1]))
);
commit;
