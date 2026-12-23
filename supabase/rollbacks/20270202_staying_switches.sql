-- Rollback of 20270202000000_staying_switches.sql: both read functions lose the new keys. The app keeps working: without them it draws the 3.10.0 behaviour. One transaction.
begin;
do $patch$
declare r record; v_def text; v_md5 text;
begin
  -- one row a function: its known body, its body after, and the one edit (anchor, new text)
  for r in select * from (values
    ('public.staff_stay_people_v1(text)', 'a118a932a24cceb28f3c028852e26a40', '32666b49c902e315598d4304744ee50d',
$a$    'count', v_st.guest_count, 'version', coalesce(v_st.version, 0),
    'names_set', v_st.names is not null or cardinality(coalesce(v_st.left_out, '{}'::uuid[])) > 0,
    'lead_set', v_st.lead_companion_id is not null and not (v_st.lead_companion_id = any (coalesce(v_st.left_out, '{}'::uuid[]))),
    'lead_locked', v_st.lead_companion_id is not null and not v_manage, -- set_stay_lead_v1 lets staff choose a lead only while nobody did
    'off', (select coalesce(jsonb_agg(jsonb_build_object('companion_id', c.id, 'name', case when v_manage then btrim(c.name) else public.staff_redact_v1(btrim(c.name)) end,
                                                         'age_group', c.age_group, 'has_id', c.id_photo_path is not null) order by c.created_at, c.id), '[]'::jsonb)
              from public.guest_companions c
             where v_guest is not null and c.guest_id = v_guest and c.property_id = e.property_id and c.id = any (coalesce(v_st.left_out, '{}'::uuid[]))), -- the people switched off for this stay$a$,
$b$    'count', v_st.guest_count, 'version', coalesce(v_st.version, 0),$b$),
    ('public.staff_stay_id_photos_v1(text)', '9a5914b9a8f6ba66ba3dbfd2b4e13bfb', '18394bc7f292e85bf48a3c6aed5e998d',
$a$'path', c.id_photo_path, 'box', c.id_face_box)$a$, $b$'path', c.id_photo_path)$b$)
  ) as t(fn, md5_from, md5_to, was, now_) loop
    select md5(replace(p.prosrc, chr(13), '')), replace(pg_get_functiondef(p.oid), chr(13), '') into v_md5, v_def from pg_proc p where p.oid = to_regprocedure(r.fn);
    continue when v_md5 = r.md5_to; -- already done
    if v_md5 is distinct from r.md5_from then
      raise exception 'staying switches rollback: % is not a known body (md5 %): re-cut it from the live body', r.fn, coalesce(v_md5, 'missing') using errcode = '55000';
    end if;
    if (length(v_def) - length(replace(v_def, r.was, ''))) <> length(r.was) then
      raise exception 'staying switches rollback: the anchor is not in % exactly once', r.fn using errcode = '55000';
    end if;
    execute replace(v_def, r.was, r.now_);
    select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.oid = to_regprocedure(r.fn);
    if v_md5 is distinct from r.md5_to then
      raise exception 'staying switches rollback: % did not come out as reviewed (md5 %)', r.fn, v_md5 using errcode = '55000';
    end if;
  end loop;
end $patch$;
commit;
