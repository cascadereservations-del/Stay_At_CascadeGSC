-- Rollback of 20270128000500_r5_supplies_role.sql (r5_server_20270128, 6 of 7). Roll back 7 (the data) first.
-- Puts the 13 patched bodies back (reverse anchor patches: each must be this release's body (md5), each r5 text must occur exactly once, and the
-- result must be the repo-chain body again (md5)), and the three role checks back to the list without 'supplies'.
-- Refuses (55000) while any account, item request or prepare answer holds the value 'supplies' (roll back 20270128_r5_supplies_role_data first,
-- or change such an account back to laundry in the app). Push rows that name 'supplies' also name 'laundry', so they keep routing. One transaction.
begin;

do $r$
begin
  if to_regclass('public.r5_supplies_role_audit') is not null then
    raise exception using errcode = '55000', message = 'r5 supplies role rollback: roll back 20270128_r5_supplies_role_data.sql first';
  end if;
  if exists (select 1 from public.staff_access_profiles where role = 'supplies') or exists (select 1 from public.item_requests where requester_role = 'supplies')
     or exists (select 1 from public.stay_prep_answers where role = 'supplies') then
    raise exception using errcode = '55000', message = 'r5 supplies role rollback: a row still holds the role value supplies (accounts, item requests or prepare answers)';
  end if;
end $r$;

do $p$
declare r record; v_def text; v_md5 text; i int; v_n int;
begin
  for r in select * from (values
    ('public.staff_access_allowed(text,text,timestamptz,text)', 'd0fa6026fec05670de5770b81665311c', '81991a28a4b680830a1c5582d6af2b66',
     array[$a$    when p_role='laundry' then p_action in ('read_operations','report_supply')$a$],
     array[$a$    when p_role in ('supplies','laundry') then p_action in ('read_operations','report_supply')$a$]),
    ('public.manage_staff_access(uuid,text,text,uuid[],text)', 'c3211f51b6921d0f3f090e09213c98f0', '897eefdc21f79b1d602f896d5bb56ae0',
     array[$a$p_role not in ('owner','admin','finance','inspector','cleaner','maintenance','laundry')$a$],
     array[$a$p_role not in ('owner','admin','finance','inspector','cleaner','maintenance','laundry','supplies')$a$]),
    ('public.staff_stay_marks_v1(text,date)', '6972482dddad3eb6e212cce9446a1cba', 'a886b3df77420fdaa808cbc3b7ec77d0',
     array[$a$c.role not in ('owner', 'admin', 'finance', 'cleaner', 'inspector', 'maintenance', 'laundry')$a$],
     array[$a$c.role not in ('owner', 'admin', 'finance', 'cleaner', 'inspector', 'maintenance', 'laundry', 'supplies')$a$]),
    ('public.staff_prep_tick_v1(text,text,boolean)', 'f0a589b8a16250b8784bee352aaa03f4', '96ea4d6e70af2cd9def2fe4453e9a565',
     array[$a$c.role not in ('owner', 'admin', 'finance', 'cleaner', 'inspector', 'maintenance', 'laundry')$a$],
     array[$a$c.role not in ('owner', 'admin', 'finance', 'cleaner', 'inspector', 'maintenance', 'laundry', 'supplies')$a$]),
    ('public.prep_handoff_v1(uuid,text,text,text)', '270c5c715a82e0ec58946458d0c6927e', '46b8e287f6ba430c89dc4880fbe7acc7',
     array[$a$  if p_kind is null or p_kind not in ('laundry_ready', 'tell_laundry') then$a$,
           $a$v_role not in ('laundry', 'owner', 'admin')$a$,
           $a$else array['laundry'] end;$a$,
           $a$v_title := 'Laundry ready: standard set packed';$a$],
     array[$a$  p_kind := case p_kind when 'supplies_ready' then 'laundry_ready' when 'tell_supplies' then 'tell_laundry' else p_kind end; -- r5 supplies: the new words
  if p_kind is null or p_kind not in ('laundry_ready', 'tell_laundry') then$a$,
           $a$v_role not in ('supplies', 'laundry', 'owner', 'admin')$a$,
           $a$else array['supplies', 'laundry'] end;$a$,
           $a$v_title := 'Supplies ready: standard set packed';$a$]),
    ('public.entry_role_ok(uuid)', 'bd566ac74fd63af1dc633544d97424c0', '797618f85adf4880330b073bafa53244',
     array[$a$p.disabled_at is null and p.role <> 'laundry')$a$],
     array[$a$p.disabled_at is null and p.role not in ('supplies', 'laundry'))$a$]),
    ('public.entry_owner_overview_v1(uuid)', '01ec35d8a4c7a8ba4015e96d956f83ad', '76f64fb26b1cfb627386c2b1cf1dd2a9',
     array[$a$p.disabled_at is null and p.role <> 'laundry')$a$],
     array[$a$p.disabled_at is null and p.role not in ('supplies', 'laundry'))$a$]),
    ('public.s137_other_side_v1(text)', 'e42891b69945aa4ee88c24d2e3e13937', '3ec809f04e65145e3158f820e7ad97d8',
     array[$a$  select case when p_role = 'laundry' then array['cleaner', 'inspector']
              when p_role in ('cleaner', 'inspector') then array['laundry']
              else array['cleaner', 'inspector', 'laundry'] end$a$],
     array[$a$  select case when p_role in ('supplies', 'laundry') then array['cleaner', 'inspector']
              when p_role in ('cleaner', 'inspector') then array['supplies', 'laundry']
              else array['cleaner', 'inspector', 'supplies', 'laundry'] end$a$]),
    ('public.s137_role_label_v1(text)', '7fd586399a9cbe8c9adb38811b049dc4', '503c7def549a7f388ed83d8583a78d8a',
     array[$a$when p_role = 'laundry' then 'Laundry'$a$],
     array[$a$when p_role in ('supplies', 'laundry') then 'Supplies'$a$]),
    ('public.s138_item_request_core_v1(uuid,text,jsonb,text,text,text)', 'f2c7504337a83d4c5fc6df6151acf5b7', 'ff83c19c901a1ffa71e67f043e2f5352',
     array[$a$array['owner', 'admin', 'cleaner', 'inspector', 'laundry']$a$],
     array[$a$array['owner', 'admin', 'cleaner', 'inspector', 'supplies', 'laundry']$a$]),
    ('public.prep_list_changed_v1(uuid,text,text)', '7cb69ce9703337610f11f56aa7358831', 'f69873366715cb8e14b317f3e9b409c5',
     array[$a$array['cleaner', 'inspector', 'laundry']$a$],
     array[$a$array['cleaner', 'inspector', 'supplies', 'laundry']$a$]),
    ('public.supply_arrival_v1(date,uuid)', '68c72d97e3977dce115a0e95037d84b3', 'b75f169776f3cec1fc57a60412dfd0ad',
     array[$a$array['cleaner', 'inspector', 'laundry']$a$],
     array[$a$array['cleaner', 'inspector', 'supplies', 'laundry']$a$]),
    ('public.staff_push_role_recipients_v1(uuid,text[],uuid,uuid)', 'fbdad08f256284a0701ce8198faf37ce', 'b02cdbb0d84eb7abc2309c47910c1d2a',
     array[$a$     and ((p.role = any(coalesce(p_roles, '{}'::text[]))$a$],
     array[$a$     and (((p.role = any(coalesce(p_roles, '{}'::text[])) or (p.role in ('supplies', 'laundry') and coalesce(p_roles, '{}'::text[]) && array['supplies', 'laundry']))$a$])
  ) t(sig, old_md5, new_md5, anchors, repls) loop
    select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.oid = to_regprocedure(r.sig);
    if v_md5 = r.old_md5 then continue; end if;  -- rolled back already
    if v_md5 is distinct from r.new_md5 then
      raise exception using errcode = '55000', message = format('r5 supplies role rollback: %s is not this release''s body (md5 %s)', r.sig, coalesce(v_md5, 'missing'));
    end if;
    v_def := replace(pg_get_functiondef(to_regprocedure(r.sig)), chr(13), '');
    for i in reverse cardinality(r.repls) .. 1 loop
      v_n := (length(v_def) - length(replace(v_def, r.repls[i], ''))) / length(r.repls[i]);
      if v_n <> 1 then raise exception using errcode = '55000', message = format('r5 supplies role rollback: r5 text %s of %s found %s times (want 1)', i, r.sig, v_n); end if;
      v_def := replace(v_def, r.repls[i], r.anchors[i]);
    end loop;
    execute v_def;
    select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.oid = to_regprocedure(r.sig);
    if v_md5 is distinct from r.old_md5 then
      raise exception using errcode = '55000', message = format('r5 supplies role rollback: %s went back to md5 %s, want %s', r.sig, v_md5, r.old_md5);
    end if;
  end loop;
end $p$;

comment on function public.staff_access_allowed(text, text, timestamptz, text) is
  'Role/action matrix for named staff. p_aal is ignored since D-094 (2026-09-13). s110: report_supply (owner, admin, inspector, cleaner, laundry); laundry = read_operations + report_supply only. cassy inbox: read_guest_inbox_limited (cleaner only: the five-recent guest inbox).';

do $c$
declare r record;
begin
  for r in select * from (values ('public.staff_access_profiles', 'staff_access_profiles_role_check', 'role'),
                                 ('public.item_requests', 'item_requests_requester_role_check', 'requester_role'),
                                 ('public.stay_prep_answers', 'stay_prep_answers_role_check', 'role')) t(tbl, con, col) loop
    execute format('alter table %s drop constraint if exists %I', r.tbl, r.con);
    execute format('alter table %s add constraint %I check (%I in (''owner'', ''admin'', ''finance'', ''inspector'', ''cleaner'', ''maintenance'', ''laundry''))', r.tbl, r.con, r.col);
  end loop;
end $c$;
notify pgrst, 'reload schema';
commit;
