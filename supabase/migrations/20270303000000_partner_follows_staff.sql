-- partner_follows_staff (Dec 31, 2026). Lloyd: the on-ground contact follows the staff record; the letter's signature is a setting, not code.
--   1. When a staff member's contact number changes and the old number is the one guests are given (app_settings onground_phone), the new
--      number replaces it. The guide, Cassy and the scheduled messages already read that one setting, so nothing else changes.
--      The name guests see stays as typed in House details. An empty or malformed number never replaces a working one.
--   2. app_settings letter_signature: the name under the guest guide's welcome letter (public text, readable by the guide).
--      set_letter_signature_v1 lets an owner or admin change it.
create or replace function public.onground_phone_follow_v1() returns trigger
language plpgsql security definer set search_path = '' as $fn$
declare
  v_old text := right(regexp_replace(coalesce(old.contact_number, ''), '\D', '', 'g'), 10);
  v_new text := btrim(coalesce(new.contact_number, ''));
begin
  -- same shape set_house_details_v1 accepts, and at least 10 digits
  if char_length(v_old) = 10 and v_new ~ '^[0-9+][0-9 ().-]{5,19}$' and char_length(regexp_replace(v_new, '\D', '', 'g')) >= 10 then
    update public.app_settings a set value = to_jsonb(v_new), updated_at = now()
     where a.key = 'onground_phone' and right(regexp_replace(coalesce(a.value #>> '{}', ''), '\D', '', 'g'), 10) = v_old;
  end if;
  return null;
end;
$fn$;
revoke all on function public.onground_phone_follow_v1() from public, anon, authenticated, service_role;
comment on function public.onground_phone_follow_v1() is 'Trigger on staff_details: app_settings onground_phone follows the contact number of the staff member whose number it is.';

drop trigger if exists staff_details_onground_follow on public.staff_details;
create trigger staff_details_onground_follow after update of contact_number on public.staff_details
  for each row when (old.contact_number is distinct from new.contact_number)
  execute function public.onground_phone_follow_v1();

insert into public.app_settings (key, value, updated_at) values ('letter_signature', to_jsonb('Marifel'::text), now())
on conflict (key) do nothing;

create or replace function public.set_letter_signature_v1(p_property_id uuid, p_name text) returns jsonb
language plpgsql security definer set search_path = '' as $fn$
declare v_name text := btrim(coalesce(p_name, ''));
begin
  if auth.uid() is null or p_property_id is null or coalesce(public._folio_role_v1(p_property_id, 'manage_operations'), '') not in ('owner', 'admin') then
    return jsonb_build_object('ok', false, 'outcome', 'denied');
  end if;
  if char_length(v_name) not between 1 and 40 or v_name ~ '[[:cntrl:]]' then
    return jsonb_build_object('ok', false, 'outcome', 'invalid_input', 'field', 'letter_signature');
  end if;
  insert into public.app_settings (key, value, updated_at) values ('letter_signature', to_jsonb(v_name), now())
  on conflict (key) do update set value = excluded.value, updated_at = excluded.updated_at;
  return jsonb_build_object('ok', true, 'outcome', 'saved');
end;
$fn$;
revoke all on function public.set_letter_signature_v1(uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.set_letter_signature_v1(uuid, text) to authenticated;
comment on function public.set_letter_signature_v1(uuid, text) is 'Owner or admin. Saves the name under the guest guide welcome letter (app_settings letter_signature). Outcomes: saved, invalid_input, denied.';
