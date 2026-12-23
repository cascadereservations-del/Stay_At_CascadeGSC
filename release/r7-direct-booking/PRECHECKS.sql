-- r7_direct_booking_20270131: read-only pre-checks for production, run BEFORE the release's migrations (Stay_At_CascadeGSC #141, #142, #146).
-- Selects only: no writes. Release-R7.ps1 wraps this file in "begin transaction read only; ... rollback;".
-- One row per check: name, ok, detail. Every row must be ok = true before the apply (14 rows).
-- Only counts, md5 sums and yes/no are printed: no name, phone, address or row data leaves the database.
-- Rows 1 to 5 are the live checks of the second audit (AUDIT-2 section 6), first on purpose. Row 1 is a stop, rows 2 to 5 are information.
-- Rows 6 to 13 are stops: they repeat the migrations' own md5 guards and needs, so a mismatch shows before any backup or apply.
-- Row 14 is information only.
with
want(sig, old_md5, new_md5) as (values
  ('public.booking_payment_first_v1(uuid)',                                       '7ea2edc6c1d03ebf9f025bbee0f3be32', 'ccf997d1ab7f15d23dd9e25adb70b9a0'),
  ('public.guest_booking_status_v1(text)',                                        '87bfd81e1478696b8a708c255893daa4', 'ff3e419d1e0f34b8b5105744fde518de'),
  ('public.supersede_pending_direct_requests_v1(uuid,text,text,date,date)',       '369ab88bb5f758eb3c7b59971b9876eb', 'db30ae642d8b888e1df698b79df5ddc7'),
  ('public.intake_resolve_v1(text)',                                              '64ffcb02cd302c03040dd5932e15266d', '42e685a38f578e76651a464e44c77a62'),
  ('public.intake_guest_context_v1(text)',                                        'da7e8b975bfae7123a90c28910aec834', '82f3ae4c09c25358c74ebd032bb416da'),
  ('public.staff_pay_my_requests_v1()',                                           'b636bad185e8ae4f779f84c8ea8cb73b', 'a966f5149b50bee604b2a5851a256259')
),
live as (
  select w.sig, w.old_md5, w.new_md5, md5(replace(p.prosrc, chr(13), '')) as got
    from want w left join pg_proc p on p.oid = to_regprocedure(w.sig)
),
contact as (
  select count(*) filter (where key = 'onground_name' and btrim(value #>> '{}') <> '') as name_set,
         count(*) filter (where key = 'onground_phone' and btrim(value #>> '{}') <> '') as phone_set
    from public.app_settings where key in ('onground_name', 'onground_phone')
),
past as (
  select count(*) as n
    from public.booking_inquiries b
   where b.source = 'direct' and b.status = 'confirmed' and coalesce(b.security_deposit_required, 0) > 0
     and not exists (select 1 from public.booking_payments p where p.booking_id = b.id and p.kind = 'security_deposit' and p.voided_at is null)
     and coalesce((select sum(p.amount) from public.booking_payments p where p.booking_id = b.id and p.kind = 'stay' and p.direction = 'in' and p.voided_at is null), 0)
           >= coalesce(b.total_amount, 0) + b.security_deposit_required
     and coalesce(b.total_amount, 0) > 0
),
checks(seq, name, ok, detail) as (
  select 1, 'the on-ground partner name and mobile are filled in the app (Templates, House details): guest messages now read only those',
         name_set = 1 and phone_set = 1,
         'name ' || case when name_set = 1 then 'yes' else 'NO' end || ', mobile ' || case when phone_set = 1 then 'yes' else 'NO' end from contact
  union all
  select 2, 'info: could the functions already read the receipt comparisons and the shopping list (both true = that fault never showed live)', true,
         'receipt comparisons ' || coalesce(has_table_privilege('service_role', to_regclass('public.payment_evidence_comparisons'), 'select')::text, 'no table')
           || ', shopping list ' || coalesce(has_table_privilege('service_role', to_regclass('public.inventory_shopping_list'), 'select')::text, 'no table')
  union all
  select 3, 'info: past direct bookings paid stay + deposit in one receipt with no deposit saved (add each deposit by hand in the app)', true,
         n::text || ' booking(s)' from past
  union all
  select 4, 'info: coming direct stays whose calendar line carries the guest name (after DEPLOY the site no longer gets those lines)', true,
         (select count(*)::text from public.calendar_events where raw_summary like 'Direct booking%' and status <> 'cancelled' and checkout_date >= (now() at time zone 'Asia/Manila')::date) || ' stay(s)'
  union all
  select 5, 'info: direct bookings saved as "Guest", and confirmed ones with no guest card', true,
         (select count(*)::text from public.booking_inquiries where source = 'direct' and guest_name = 'Guest') || ' named Guest, '
           || (select count(*)::text from public.booking_inquiries where source = 'direct' and status = 'confirmed' and guest_id is null) || ' with no guest card'
  union all
  select 6, 'this release is not applied yet (no ledger row 20270131000100, 0200 or 0300; its new functions are absent)',
         not exists (select 1 from supabase_migrations.schema_migrations where version in ('20270131000100', '20270131000200', '20270131000300'))
           and to_regprocedure('public.guest_request_items_v1(text)') is null and to_regprocedure('public.set_direct_stay_people_v1(uuid,text[])') is null
           and to_regprocedure('public.staff_inquiry_details_v1(uuid)') is null and to_regprocedure('public.telegram_receipt_check_v1(uuid)') is null,
         (select count(*)::text || ' of 3 ledger rows' from supabase_migrations.schema_migrations where version in ('20270131000100', '20270131000200', '20270131000300'))
  union all
  select 7, 'Staff 3.9.3''s database release is complete in the ledger (20270128000700, 20270129000000..0300)',
         (select count(*) from supabase_migrations.schema_migrations where version in ('20270128000700', '20270129000000', '20270129000100', '20270129000200', '20270129000300')) = 5,
         (select count(*)::text || ' of 5 ledger rows' from supabase_migrations.schema_migrations where version in ('20270128000700', '20270129000000', '20270129000100', '20270129000200', '20270129000300'))
  union all
  select 8, 'guest_prep_memory_v1 is the body #141 was cut from (99f10df6)',
         coalesce((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public.guest_prep_memory_v1(uuid,text)')) = '99f10df6e8a7ee99c99813e5116037c6', false),
         coalesce((select md5(replace(p.prosrc, chr(13), '')) from pg_proc p where p.oid = to_regprocedure('public.guest_prep_memory_v1(uuid,text)')), 'missing')
  union all
  select 9, 'the 6 functions #142 patches are the bodies it was cut from',
         (select bool_and(coalesce(got = old_md5, false)) from live),
         (select count(*) filter (where got = old_md5)::text || ' of 6 match' || coalesce('; not: ' || string_agg(sig, ', ') filter (where got is distinct from old_md5), '') from live)
  union all
  select 10, 'the booking tables, the shopping list and the receipt comparisons exist',
         (select count(*) from unnest(array['public.booking_inquiries', 'public.booking_payments', 'public.booking_holds', 'public.calendar_events', 'public.guests', 'public.inventory_shopping_list',
                                            'public.payment_evidence_comparisons', 'public.app_settings']) x(rel) where to_regclass(x.rel) is not null) = 8,
         (select count(*)::text || ' of 8 present' from unnest(array['public.booking_inquiries', 'public.booking_payments', 'public.booking_holds', 'public.calendar_events', 'public.guests',
                                            'public.inventory_shopping_list', 'public.payment_evidence_comparisons', 'public.app_settings']) x(rel) where to_regclass(x.rel) is not null)
  union all
  select 11, 'the hold and stay-time functions the site uses exist (stay_time_quote_v1, _booking_policy_v1)',
         to_regprocedure('public.stay_time_quote_v1(date,date,uuid)') is not null and to_regprocedure('public._booking_policy_v1()') is not null,
         case when to_regprocedure('public.stay_time_quote_v1(date,date,uuid)') is not null and to_regprocedure('public._booking_policy_v1()') is not null then 'both present' else 'missing' end
  union all
  select 12, 'the booking settings row is readable (an object, or no row yet)',
         not exists (select 1 from public.app_settings where key = 'booking_policy' and jsonb_typeof(value) <> 'object'),
         coalesce((select jsonb_typeof(value) from public.app_settings where key = 'booking_policy'), 'no row yet')
  union all
  select 13, 'the early check-in price is PHP 100 an hour (9:00 AM is then PHP 500)',
         coalesce((public._booking_policy_v1() ->> 'early_fee_per_hour')::numeric = 100, false),
         'PHP ' || coalesce(public._booking_policy_v1() ->> 'early_fee_per_hour', 'not set')
  union all
  select 14, 'info: the limits now (hours before check-in a guest may ask for, and guests)', true,
         'early ' || coalesce(public._booking_policy_v1() ->> 'early_max_hours', '?') || ' h, guests ' || coalesce(public._booking_policy_v1() ->> 'max_guests', '?')
)
select name, ok, detail from checks order by seq;
