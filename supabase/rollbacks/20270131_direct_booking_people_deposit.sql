-- Rollback of 20270131000200_direct_booking_people_deposit.sql. Rows already written (names on a stay, deposit payments) stay. One transaction: a refusal changes nothing.
begin;
do $patch$
declare r record; v_def text; v_md5 text;
begin
  -- one row a function: its known body, its body after, and the edits (anchor, new text), done in order
  for r in select * from (values
    ('public.booking_payment_first_v1(uuid)', 'ccf997d1ab7f15d23dd9e25adb70b9a0', '7ea2edc6c1d03ebf9f025bbee0f3be32', array[$b$  on conflict (idempotency_key) do nothing;
  -- 23 Dec 2026: the site lets a guest send the refundable deposit in the same transfer. A receipt of exactly the stay plus the deposit is both:
  -- before, the deposit was dropped, asked for again, and missing from a refund.
  if b.security_deposit_required > 0 and v_amount - round(b.security_deposit_required, 2) in (round(b.deposit_amount, 2), round(b.total_amount, 2)) then
    insert into public.booking_payments (property_id, booking_id, kind, amount, method, reference, received_on, evidence_candidate_id, recorded_by, idempotency_key)
    values (b.property_id, b.id, 'security_deposit', round(b.security_deposit_required, 2), v_method, v_ref,
            (coalesce(v_at, b.submitted_at, now()) at time zone 'Asia/Manila')::date, coalesce(v_amount_candidate, v_candidate), v_actor, 'first-dep:' || b.id::text)
    on conflict (idempotency_key) do nothing;
  end if;
  return (select$b$, $a$  on conflict (idempotency_key) do nothing;
  return (select$a$]),
    ('public.guest_booking_status_v1(text)', 'ff3e419d1e0f34b8b5105744fde518de', '87bfd81e1478696b8a708c255893daa4', array[$b$    'security_deposit_paid', b.security_deposit_required is not null and coalesce((select sum(p.amount) from public.booking_payments p
                               where p.booking_id = b.id and p.kind = 'security_deposit' and p.direction = 'in' and p.voided_at is null), 0) >= b.security_deposit_required,
    'hold_status', h.status,$b$, $a$    'hold_status', h.status,$a$]),
    ('public.supersede_pending_direct_requests_v1(uuid,text,text,date,date)', 'db30ae642d8b888e1df698b79df5ddc7', '369ab88bb5f758eb3c7b59971b9876eb', array[$b$     and (b.submitted_at > now() - interval '24 hours'
          or exists (select 1 from public.booking_holds h where h.booking_id = b.id and h.status = 'active')) -- a hold that ended but is not released yet (the job runs hourly)
$b$, $a$     and b.submitted_at > now() - interval '24 hours'
$a$]),
    ('public.intake_resolve_v1(text)', '42e685a38f578e76651a464e44c77a62', '64ffcb02cd302c03040dd5932e15266d', array[$b$b.checkin_date, b.checkout_date, b.pax::integer, coalesce(nullif(btrim(b.guest_name), ''), g.name) -- the name on this booking: a relative may share the phone
$b$, $a$b.checkin_date, b.checkout_date, b.pax::integer, g.name
$a$]),
    ('public.intake_guest_context_v1(text)', '82f3ae4c09c25358c74ebd032bb416da', 'da7e8b975bfae7123a90c28910aec834', array[$b$        select jsonb_agg(jsonb_build_object('name', w.name, 'has_id', w.has_id, 'id_type', w.id_type, 'saved', w.k = 0) order by w.k, w.at, w.o)
          from (select c.name, c.id_photo_path is not null as has_id, c.id_type, 0 as k, c.created_at as at, 0::bigint as o
                  from public.guest_companions c where c.guest_id = r.guest_id and not (c.id = any (coalesce(s.left_out, '{}'::uuid[])))
                union all
                -- typed at booking, no record yet: only as many as are still missing, so a name corrected on the form is not asked for twice
                select t.x, false, null, 1, null, t.o from (
                  select btrim(n.x) as x, n.o, row_number() over (order by n.o) as i,
                         count(*) over () + (select count(*) from unnest(string_to_array(s.names, ',')) y(z), public.guest_companions c
                                              where c.guest_id = r.guest_id and lower(btrim(c.name)) = lower(btrim(y.z)) and lower(btrim(y.z)) <> lower(btrim(coalesce(r.guest_name, ''))))
                         - (select count(*) from public.guest_companions c where c.guest_id = r.guest_id and not (c.id = any (coalesce(s.left_out, '{}'::uuid[])))
                                                  and lower(btrim(c.name)) <> lower(btrim(coalesce(r.guest_name, '')))) as missing
                    from unnest(string_to_array(s.names, ',')) with ordinality n(x, o)
                   where btrim(n.x) <> '' and lower(btrim(n.x)) <> lower(btrim(coalesce(r.guest_name, '')))
                     and not exists (select 1 from public.guest_companions c where c.guest_id = r.guest_id and lower(btrim(c.name)) = lower(btrim(n.x)))) t
                 where t.i <= t.missing) w), '[]'::jsonb) end);$b$, $a$        select jsonb_agg(jsonb_build_object('name', c.name, 'has_id', c.id_photo_path is not null, 'id_type', c.id_type) order by c.created_at)
          from public.guest_companions c where c.guest_id = r.guest_id), '[]'::jsonb) end);$a$, $b$  -- who this stay is for: people left off it are not listed, and names given for it without a record yet are
  select c.uid into v_uid from public.calendar_events c
   where c.property_id = r.property_id and c.status = 'confirmed' and (c.uid = 'cascade-direct-' || r.booking_id::text or c.linked_reservation_id = r.booking_id)
   order by (c.uid = 'cascade-direct-' || r.booking_id::text) desc, c.uid limit 1;
  select * into s from public.stay_staying x where x.property_id = r.property_id and x.stay_uid = v_uid;
  return jsonb_build_object(
    'ref', r.ref$b$, $a$  return jsonb_build_object(
    'ref', r.ref$a$, $b$declare r record; v_uid text; s public.stay_staying%rowtype;
$b$, $a$declare r record;
$a$]),
    ('public.staff_pay_my_requests_v1()', 'a966f5149b50bee604b2a5851a256259', 'b636bad185e8ae4f779f84c8ea8cb73b', array[$b$if v_uid is null or not (coalesce(public.current_staff_authorized('submit_cleaning', c_prop), false) or coalesce(public.r5_caller_role_v1() in ('supplies', 'laundry'), false)) then -- supplies are paid here too; they see only their own rows$b$, $a$if v_uid is null or not public.current_staff_authorized('submit_cleaning', c_prop) then$a$])
  ) as t(fn, md5_from, md5_to, edits) loop
    select md5(replace(p.prosrc, chr(13), '')), replace(pg_get_functiondef(p.oid), chr(13), '') into v_md5, v_def from pg_proc p where p.oid = to_regprocedure(r.fn);
    continue when v_md5 = r.md5_to; -- already done
    if v_md5 is distinct from r.md5_from then
      raise exception 'direct booking people deposit rollback: % is not a known body (md5 %): re-cut it from the live body', r.fn, coalesce(v_md5, 'missing') using errcode = '55000';
    end if;
    for i in 1 .. array_length(r.edits, 1) / 2 loop
      if (length(v_def) - length(replace(v_def, r.edits[2 * i - 1], ''))) <> length(r.edits[2 * i - 1]) then
        raise exception 'direct booking people deposit rollback: anchor % is not in % exactly once', i, r.fn using errcode = '55000';
      end if;
      v_def := replace(v_def, r.edits[2 * i - 1], r.edits[2 * i]);
    end loop;
    execute v_def;
    select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.oid = to_regprocedure(r.fn);
    if v_md5 is distinct from r.md5_to then raise exception 'direct booking people deposit rollback: % did not reach its known body (md5 %)', r.fn, v_md5 using errcode = '55000'; end if;
  end loop;
end $patch$;
revoke select on public.inventory_shopping_list from service_role;
drop function if exists public.set_direct_stay_people_v1(uuid, text[]);
drop function if exists public.staff_inquiry_details_v1(uuid);
drop function if exists public.telegram_receipt_check_v1(uuid);
commit;
