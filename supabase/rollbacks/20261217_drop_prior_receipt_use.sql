-- Rollback of 20261217000000_drop_prior_receipt_use.sql: recreates public.prior_receipt_use_v1(uuid) exactly as 20260920010000 made it
-- (body md5 02747ee9c4296f41e44721421a758977, execute for service_role only, same comment). Nothing calls it since upload-booking-receipt
-- moved to receipt_prior_use_v1 (BW1); to bring the old caller back too, also redeploy upload-booking-receipt from waves 3415c56.
-- The two indexes it reads were never dropped. Run with run-sql-on-host.sh.
begin;

create or replace function public.prior_receipt_use_v1(p_candidate_id uuid)
returns table (booking_id uuid, guest_name text, seen_at timestamptz, match text)
language sql
security definer
stable
set search_path to ''
as $function$
  select c.booking_id,
         b.guest_name,
         c.created_at as seen_at,
         case when c.content_hash = s.content_hash then 'image' else 'reference' end as match
  from public.payment_evidence_candidates s
  join public.payment_evidence_candidates c
    on  c.property_id = s.property_id
    and c.booking_id <> s.booking_id
    and (c.content_hash = s.content_hash
         or (s.normalized_reference is not null
             and c.normalized_reference = s.normalized_reference))
  join public.booking_inquiries b on b.id = c.booking_id
  where s.id = p_candidate_id
  order by c.created_at desc
  limit 3;
$function$;

-- Restated in full: a rehearsal restores --no-acl, where the original revoke is missing.
revoke all on function public.prior_receipt_use_v1(uuid) from public, anon, authenticated;
grant execute on function public.prior_receipt_use_v1(uuid) to service_role;

comment on function public.prior_receipt_use_v1(uuid) is
  'SPEC-10: other bookings at the same property that already carried this receipt image or reference number. Newest first, at most 3. Advisory only - it never blocks a Confirm tap.';

commit;
