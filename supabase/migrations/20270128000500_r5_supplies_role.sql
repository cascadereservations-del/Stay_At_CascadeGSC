-- r5_server_20270128 (6 of 7): the role 'supplies' (owner 2026-12-21, his words: "rename laundry (word and function) to supplies").
-- Code acceptance only: after this file every check, function and routing rule takes 'supplies' and the old value 'laundry' as the same
-- role. No row changes here: the values are changed by 20270128000600_r5_supplies_role_data.sql, its own release step after the app is live.
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
--
-- WHAT IT CHANGES (inventory of every live place where the role value 'laundry' matters; the r5-new objects were renamed in files 1-5)
--   checks       staff_access_profiles_role_check, item_requests_requester_role_check, stay_prep_answers_role_check: 'supplies' added
--                (dropped and added again; every existing row passes).
--   gates        staff_access_allowed           supplies = read_operations + report_supply, like laundry (cassy_inbox body)
--                manage_staff_access            the role list takes 'supplies' (s110 patch)
--                staff_stay_marks_v1            the role list takes 'supplies' (s140 body)
--                staff_prep_tick_v1             the role list takes 'supplies' (s139 body)
--                prep_handoff_v1                laundry_ready is the supplies side; p_kind 'supplies_ready' / 'tell_supplies' are the new words
--                                               for 'laundry_ready' / 'tell_laundry'; the push title says Supplies (s138 body)
--                entry_role_ok                  no door button for supplies either (entry_unlock body)
--                entry_owner_overview_v1        supplies is left out of the door list like laundry (entry_default_keys body)
--   routing      s137_other_side_v1             the other side of supplies is the cleaner side; of the cleaner side: supplies + laundry
--                s137_role_label_v1             'Supplies' for supplies and laundry (push titles: "Extra items requested: supplies")
--                s138_item_request_core_v1      a guest's request also names 'supplies' in its audience
--                prep_list_changed_v1           audience also names 'supplies'
--                supply_arrival_v1              the 16:00 "What are you preparing" audience also names 'supplies'
--                staff_push_role_recipients_v1  an audience naming supplies or laundry reaches an account of either value
--   Audiences name both values ('supplies', 'laundry') so the push edge function deployed today and the new one both route them.
--   Kept on purpose: the supply_reminders kinds prep_laundry_ready / prep_tell_laundry and prep_handoff_v1's p_kind values (internal codes the
--   app and notify-staff-supply already use); the finance category keyword 'laundry' and the house fact 'laundry' (washing linen itself).
-- Each body is patched from the live body (pg_get_functiondef): it must be the repo-chain body (md5) or already this release's (skipped), each
-- anchor must occur exactly once, and the result must have this release's md5, else 55000 and nothing changes.
-- Rollback: supabase/rollbacks/20270128_r5_supplies_role.sql (reverse patches; refuses while any row holds the value 'supplies').

do $g$
begin
  if to_regprocedure('public.r5_is_supplies_role(text)') is null or to_regclass('public.supplies_handoffs') is null then
    raise exception 'r5 supplies role: apply 20270128000000 to 20270128000400 first' using errcode = '55000';
  end if;
end $g$;

-- 1. checks -------------------------------------------------------------------------------------------------------------------------------------------
do $c$
declare
  r record; v_def text;
  c_old constant text := 'CHECK ((%s = ANY (ARRAY[''owner''::text, ''admin''::text, ''finance''::text, ''inspector''::text, ''cleaner''::text, ''maintenance''::text, ''laundry''::text])))';
  c_new constant text := 'CHECK ((%s = ANY (ARRAY[''owner''::text, ''admin''::text, ''finance''::text, ''inspector''::text, ''cleaner''::text, ''maintenance''::text, ''laundry''::text, ''supplies''::text])))';
begin
  for r in select * from (values ('public.staff_access_profiles', 'staff_access_profiles_role_check', 'role'),
                                 ('public.item_requests', 'item_requests_requester_role_check', 'requester_role'),
                                 ('public.stay_prep_answers', 'stay_prep_answers_role_check', 'role')) t(tbl, con, col) loop
    select pg_get_constraintdef(c.oid) into v_def from pg_constraint c where c.conrelid = r.tbl::regclass and c.conname = r.con;
    if v_def = format(c_new, r.col) then continue; end if;
    if v_def is distinct from format(c_old, r.col) then
      raise exception 'r5 supplies role: % is not the s110 / s137 role list (%)', r.con, coalesce(v_def, 'missing') using errcode = '55000';
    end if;
    execute format('alter table %s drop constraint %I', r.tbl, r.con);
    execute format('alter table %s add constraint %I check (%I in (''owner'', ''admin'', ''finance'', ''inspector'', ''cleaner'', ''maintenance'', ''laundry'', ''supplies''))', r.tbl, r.con, r.col);
    select pg_get_constraintdef(c.oid) into v_def from pg_constraint c where c.conrelid = r.tbl::regclass and c.conname = r.con;
    if v_def is distinct from format(c_new, r.col) then raise exception 'r5 supplies role: % did not take (%)', r.con, v_def using errcode = '55000'; end if;
  end loop;
end $c$;

-- 2. functions: anchor patches of the live bodies --------------------------------------------------------------------------------------------------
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
    if v_md5 = r.new_md5 then continue; end if;  -- applied already
    if v_md5 is distinct from r.old_md5 then
      raise exception 'r5 supplies role: % is not the repo-chain body (md5 %): re-cut it from the live body', r.sig, coalesce(v_md5, 'missing') using errcode = '55000';
    end if;
    v_def := replace(pg_get_functiondef(to_regprocedure(r.sig)), chr(13), '');
    for i in 1 .. cardinality(r.anchors) loop
      v_n := (length(v_def) - length(replace(v_def, r.anchors[i], ''))) / length(r.anchors[i]);
      if v_n <> 1 then raise exception 'r5 supplies role: anchor % of % found % times (want 1)', i, r.sig, v_n using errcode = '55000'; end if;
      v_def := replace(v_def, r.anchors[i], r.repls[i]);
    end loop;
    execute v_def;
    select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.oid = to_regprocedure(r.sig);
    if v_md5 is distinct from r.new_md5 then
      raise exception 'r5 supplies role: % patched to md5 %, want %', r.sig, v_md5, r.new_md5 using errcode = '55000';
    end if;
  end loop;
end $p$;

comment on function public.staff_access_allowed(text, text, timestamptz, text) is
  'Role/action matrix for named staff. p_aal is ignored since D-094 (2026-09-13). s110: report_supply (owner, admin, inspector, cleaner, supplies); supplies (old value laundry) = read_operations + report_supply only. cassy inbox: read_guest_inbox_limited (cleaner only: the five-recent guest inbox). r5: supplies and laundry are the same role.';
