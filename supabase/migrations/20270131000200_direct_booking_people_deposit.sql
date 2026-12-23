-- Second app audit, 23 Dec 2026: how a direct booking travels from the booking site into the app. No screen changes and no row is rewritten.
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
--
--   1. A deposit sent with the booking (stay + deposit in one receipt) was dropped at confirmation. booking_payment_first_v1 records both parts;
--      guest_booking_status_v1 tells the guest's page that it is in.
--   2. The people named on the site reach the stay (set_direct_stay_people_v1), and the guest's ID page lists this stay's people under the name on this booking,
--      not everyone from earlier visits (intake_resolve_v1, intake_guest_context_v1).
--   3. The admin's request row gets the phone, e-mail, people and notes (staff_inquiry_details_v1).
--   4. A guest's own hold that ended but was not released yet no longer refuses their new request (supersede_pending_direct_requests_v1).
--   5. Telegram's Confirm on a receipt card (telegram_receipt_check_v1), the shopping list on the order sheet (one read grant), and "You were paid" for supplies
--      (staff_pay_my_requests_v1).
-- Bodies are patched on an anchor between md5 guards (55000, nothing changes, when a body is not the one this was cut from).
-- Rollback: supabase/rollbacks/20270131_direct_booking_people_deposit.sql

-- The people a guest named on the booking site, kept on the stay itself (stay_staying), so Who is staying and the guest's ID page start from them.
-- Someone from an earlier visit who is not named is left off this stay; their own record is not touched. A person's later edit in the app wins: a stay
-- that already has names or a version is not changed.
create or replace function public.set_direct_stay_people_v1(p_booking_id uuid, p_names text[])
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  b public.booking_inquiries%rowtype;
  v_uid text := 'cascade-direct-' || p_booking_id::text; -- the calendar uid this booking gets once it is confirmed (inquiry_one_tap)
  v_list text[]; v_names text; v_left uuid[]; v_row public.stay_staying%rowtype;
begin
  select * into b from public.booking_inquiries x where x.id = p_booking_id and x.source = 'direct' and x.status in ('pending', 'confirmed');
  if not found then return jsonb_build_object('ok', false, 'reason', 'not_found'); end if;
  if exists (select 1 from public.stay_staying s where s.property_id = b.property_id and s.stay_uid = v_uid) then return jsonb_build_object('ok', false, 'reason', 'already_set'); end if;
  -- the booker first, then the others; a comma would split a name in two, and a name that looks like a phone, e-mail or amount is not kept
  select array_agg(t.x order by t.o) into v_list from (
    select distinct on (lower(n.x)) n.x, n.o from (
      select left(btrim(regexp_replace(translate(coalesce(y.x, ''), ',', ' '), '\s+', ' ', 'g')), 80) as x, y.o
        from unnest(array[b.guest_name] || coalesce(p_names, '{}'::text[])) with ordinality y(x, o) where y.o <= 6) n
     where n.x <> '' and public.staff_redact_v1(n.x) = n.x order by lower(n.x), n.o) t;
  v_names := nullif(array_to_string(v_list, ', '), '');
  if v_names is null or char_length(v_names) > 300 then return jsonb_build_object('ok', false, 'reason', 'names'); end if;
  select coalesce(array_agg(c.id order by c.id), '{}'::uuid[]) into v_left from public.guest_companions c
   where c.property_id = b.property_id and c.guest_id = b.guest_id and lower(btrim(c.name)) <> all (select lower(z) from unnest(v_list) z);
  insert into public.stay_staying(property_id, stay_uid, names, source, version, left_out) values (b.property_id, v_uid, v_names, 'admin', 1, v_left) returning * into v_row;
  insert into public.stay_staying_history(property_id, stay_uid, action, before_state, after_state, changed_by, reason, idempotency_key)
  values (b.property_id, v_uid, 'set', null, to_jsonb(v_row), null, 'named by the guest on the booking site', 'site:' || p_booking_id::text);
  return jsonb_build_object('ok', true, 'names', cardinality(v_list), 'left_out', cardinality(v_left));
end $$;
revoke all on function public.set_direct_stay_people_v1(uuid, text[]) from public, anon, authenticated;
grant execute on function public.set_direct_stay_people_v1(uuid, text[]) to service_role;
comment on function public.set_direct_stay_people_v1(uuid, text[]) is 'submit-booking: the booker and the people named on the site, kept on the stay. Never overwrites names a person saved.';

-- What the admin's request row needs beside staff_inquiry_payments_v1: how to reach the guest, who they named, and the refundable deposit.
create or replace function public.staff_inquiry_details_v1(p_property_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not (coalesce(public.current_staff_authorized('read_finance', p_property_id), false) or coalesce(public.current_staff_authorized('approve_payment', p_property_id), false)) then
    raise exception using errcode = '42501', message = 'read_finance or approve_payment is required';
  end if;
  return coalesce((select jsonb_object_agg(b.id::text, jsonb_build_object('phone', nullif(btrim(b.guest_phone), ''), 'email', nullif(btrim(b.guest_email), ''),
             'people', (select s.names from public.stay_staying s where s.property_id = b.property_id and s.stay_uid = 'cascade-direct-' || b.id::text),
             'notes', nullif(btrim(b.notes), ''), 'deposit', b.security_deposit_required))
           from public.booking_inquiries b where b.property_id = p_property_id and b.source = 'direct' and b.status = 'pending'), '{}'::jsonb);
end $$;
revoke all on function public.staff_inquiry_details_v1(uuid) from public, anon, service_role;
grant execute on function public.staff_inquiry_details_v1(uuid) to authenticated;
comment on function public.staff_inquiry_details_v1(uuid) is 'Owner, admin and finance: phone, e-mail, people, notes and deposit of each pending direct request, by booking id.';

-- Telegram's "Confirm booking" on a receipt card read two evidence tables the service role may not read (by design), so it always answered "no longer on file".
create or replace function public.telegram_receipt_check_v1(p_comparison_id uuid)
returns jsonb language sql stable security definer set search_path = '' as $$
  select jsonb_build_object('booking_id', c.booking_id, 'amount', e.normalized_amount, 'reference', e.normalized_reference)
    from public.payment_evidence_comparisons c
    left join public.payment_evidence_candidates e on e.id = c.evidence_candidate_ids[1]
   where c.id = p_comparison_id;
$$;
revoke all on function public.telegram_receipt_check_v1(uuid) from public, anon, authenticated;
grant execute on function public.telegram_receipt_check_v1(uuid) to service_role;
comment on function public.telegram_receipt_check_v1(uuid) is 'telegram-expense: the booking, amount and reference one receipt card is about. Reads one row; the evidence tables stay closed.';

-- inventory-report reads the shopping list for the order sheet; without this the sheet left it out without a word.
grant select on public.inventory_shopping_list to service_role;

do $patch$
declare r record; v_def text; v_md5 text;
begin
  -- one row a function: its known body, its body after, and the edits (anchor, new text), done in order
  for r in select * from (values
    ('public.booking_payment_first_v1(uuid)', '7ea2edc6c1d03ebf9f025bbee0f3be32', 'ccf997d1ab7f15d23dd9e25adb70b9a0', array[$a$  on conflict (idempotency_key) do nothing;
  return (select$a$, $b$  on conflict (idempotency_key) do nothing;
  -- 23 Dec 2026: the site lets a guest send the refundable deposit in the same transfer. A receipt of exactly the stay plus the deposit is both:
  -- before, the deposit was dropped, asked for again, and missing from a refund.
  if b.security_deposit_required > 0 and v_amount - round(b.security_deposit_required, 2) in (round(b.deposit_amount, 2), round(b.total_amount, 2)) then
    insert into public.booking_payments (property_id, booking_id, kind, amount, method, reference, received_on, evidence_candidate_id, recorded_by, idempotency_key)
    values (b.property_id, b.id, 'security_deposit', round(b.security_deposit_required, 2), v_method, v_ref,
            (coalesce(v_at, b.submitted_at, now()) at time zone 'Asia/Manila')::date, coalesce(v_amount_candidate, v_candidate), v_actor, 'first-dep:' || b.id::text)
    on conflict (idempotency_key) do nothing;
  end if;
  return (select$b$]),
    ('public.guest_booking_status_v1(text)', '87bfd81e1478696b8a708c255893daa4', 'ff3e419d1e0f34b8b5105744fde518de', array[$a$    'hold_status', h.status,$a$, $b$    'security_deposit_paid', b.security_deposit_required is not null and coalesce((select sum(p.amount) from public.booking_payments p
                               where p.booking_id = b.id and p.kind = 'security_deposit' and p.direction = 'in' and p.voided_at is null), 0) >= b.security_deposit_required,
    'hold_status', h.status,$b$]),
    ('public.supersede_pending_direct_requests_v1(uuid,text,text,date,date)', '369ab88bb5f758eb3c7b59971b9876eb', 'db30ae642d8b888e1df698b79df5ddc7', array[$a$     and b.submitted_at > now() - interval '24 hours'
$a$, $b$     and (b.submitted_at > now() - interval '24 hours'
          or exists (select 1 from public.booking_holds h where h.booking_id = b.id and h.status = 'active')) -- a hold that ended but is not released yet (the job runs hourly)
$b$]),
    ('public.intake_resolve_v1(text)', '64ffcb02cd302c03040dd5932e15266d', '42e685a38f578e76651a464e44c77a62', array[$a$b.checkin_date, b.checkout_date, b.pax::integer, g.name
$a$, $b$b.checkin_date, b.checkout_date, b.pax::integer, coalesce(nullif(btrim(b.guest_name), ''), g.name) -- the name on this booking: a relative may share the phone
$b$]),
    ('public.intake_guest_context_v1(text)', 'da7e8b975bfae7123a90c28910aec834', '82f3ae4c09c25358c74ebd032bb416da', array[$a$declare r record;
$a$, $b$declare r record; v_uid text; s public.stay_staying%rowtype;
$b$, $a$  return jsonb_build_object(
    'ref', r.ref$a$, $b$  -- who this stay is for: people left off it are not listed, and names given for it without a record yet are
  select c.uid into v_uid from public.calendar_events c
   where c.property_id = r.property_id and c.status = 'confirmed' and (c.uid = 'cascade-direct-' || r.booking_id::text or c.linked_reservation_id = r.booking_id)
   order by (c.uid = 'cascade-direct-' || r.booking_id::text) desc, c.uid limit 1;
  select * into s from public.stay_staying x where x.property_id = r.property_id and x.stay_uid = v_uid;
  return jsonb_build_object(
    'ref', r.ref$b$, $a$        select jsonb_agg(jsonb_build_object('name', c.name, 'has_id', c.id_photo_path is not null, 'id_type', c.id_type) order by c.created_at)
          from public.guest_companions c where c.guest_id = r.guest_id), '[]'::jsonb) end);$a$, $b$        select jsonb_agg(jsonb_build_object('name', w.name, 'has_id', w.has_id, 'id_type', w.id_type, 'saved', w.k = 0) order by w.k, w.at, w.o)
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
                 where t.i <= t.missing) w), '[]'::jsonb) end);$b$]),
    ('public.staff_pay_my_requests_v1()', 'b636bad185e8ae4f779f84c8ea8cb73b', 'a966f5149b50bee604b2a5851a256259', array[$a$if v_uid is null or not public.current_staff_authorized('submit_cleaning', c_prop) then$a$, $b$if v_uid is null or not (coalesce(public.current_staff_authorized('submit_cleaning', c_prop), false) or coalesce(public.r5_caller_role_v1() in ('supplies', 'laundry'), false)) then -- supplies are paid here too; they see only their own rows$b$])
  ) as t(fn, md5_from, md5_to, edits) loop
    select md5(replace(p.prosrc, chr(13), '')), replace(pg_get_functiondef(p.oid), chr(13), '') into v_md5, v_def from pg_proc p where p.oid = to_regprocedure(r.fn);
    continue when v_md5 = r.md5_to; -- already done
    if v_md5 is distinct from r.md5_from then
      raise exception 'direct booking people deposit: % is not a known body (md5 %): re-cut it from the live body', r.fn, coalesce(v_md5, 'missing') using errcode = '55000';
    end if;
    for i in 1 .. array_length(r.edits, 1) / 2 loop
      if (length(v_def) - length(replace(v_def, r.edits[2 * i - 1], ''))) <> length(r.edits[2 * i - 1]) then
        raise exception 'direct booking people deposit: anchor % is not in % exactly once', i, r.fn using errcode = '55000';
      end if;
      v_def := replace(v_def, r.edits[2 * i - 1], r.edits[2 * i]);
    end loop;
    execute v_def;
    select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.oid = to_regprocedure(r.fn);
    if v_md5 is distinct from r.md5_to then raise exception 'direct booking people deposit: % did not reach its known body (md5 %)', r.fn, v_md5 using errcode = '55000'; end if;
  end loop;
end $patch$;
