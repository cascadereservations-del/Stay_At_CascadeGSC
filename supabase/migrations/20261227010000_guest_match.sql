-- 20261227010000_guest_match.sql
-- Booking folio, lane A part 2: find a returning guest by name or phone and prefill a booking form.
--   1. Table      guest_prefill_log (RLS on, no client grants; one row per prefill read)
--   2. Function   guest_name_key(text) immutable: lower-case, accents folded, spaces collapsed
--   3. Indexes    prefix indexes on the name key (guests.name, guest_profile_details.display_name)
--   4. Function   staff_guest_match_v1(property, query)  owner or admin with approve_payment; max 5 rows; no contact, ID or money key
--   5. Function   staff_guest_prefill_v1(property, guest) same gate; returns name, phone, email only; logs the read
-- Additive. No begin/commit (the runner wraps the file).

create table if not exists public.guest_prefill_log (
  id          uuid primary key default gen_random_uuid(),
  property_id uuid not null references public.properties(id),
  guest_id    uuid not null references public.guests(id),
  actor       uuid,
  created_at  timestamptz not null default now()
);
create index if not exists guest_prefill_log_guest_idx on public.guest_prefill_log (guest_id, created_at desc);
alter table public.guest_prefill_log enable row level security;
revoke all on public.guest_prefill_log from public, anon, authenticated;
revoke update, delete, truncate on public.guest_prefill_log from service_role;  -- the default privileges grant service_role everything; the log is append-only
grant select, insert on public.guest_prefill_log to service_role;
comment on table public.guest_prefill_log is 'One row each time staff prefilled a booking from a past guest (who read the contact details, when). No client access.';

create or replace function public.guest_name_key(p_text text)
returns text
language sql
immutable
parallel safe
set search_path = ''
as $$
  select btrim(regexp_replace(
    translate(lower(coalesce(p_text, '')),
      U&'\00E1\00E0\00E2\00E4\00E3\00E5\00E9\00E8\00EA\00EB\00ED\00EC\00EE\00EF\00F3\00F2\00F4\00F6\00F5\00FA\00F9\00FB\00FC\00F1\00E7',
      'aaaaaaeeeeiiiiooooouuuunc'),
    '\s+', ' ', 'g'))
$$;
revoke all on function public.guest_name_key(text) from public, anon, authenticated, service_role;
grant execute on function public.guest_name_key(text) to authenticated;

create index if not exists guests_name_key_idx
  on public.guests (property_id, (public.guest_name_key(name)) text_pattern_ops);
create index if not exists guest_profile_details_display_key_idx
  on public.guest_profile_details (property_id, (public.guest_name_key(display_name)) text_pattern_ops);

create or replace function public.staff_guest_match_v1(p_property_id uuid, p_query text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_q      text := public.guest_name_key(p_query);
  v_digits text := regexp_replace(coalesce(p_query, ''), '\D', '', 'g');
  v_phone  boolean;
  v_first  text;
  v_rows   jsonb;
begin
  if p_property_id is null
     or not coalesce(public.current_staff_authorized('approve_payment', p_property_id), false)
     or coalesce(public._folio_role_v1(p_property_id, 'approve_payment'), '') not in ('owner', 'admin') then
    return jsonb_build_object('ok', false, 'outcome', 'denied', 'matches', '[]'::jsonb);
  end if;

  -- A query that is mostly digits is a phone search (4 or more digits); anything else is a name search (3 or more characters).
  v_phone := length(v_digits) > 0 and length(v_digits) * 2 >= length(btrim(coalesce(p_query, '')));
  if (v_phone and length(v_digits) < 4) or (not v_phone and length(v_q) < 3) then
    return jsonb_build_object('ok', false, 'outcome', 'too_short', 'matches', '[]'::jsonb);
  end if;
  v_first := split_part(v_q, ' ', 1);

  select coalesce(jsonb_agg(to_jsonb(m) order by m.rk, m.last_stay_date desc nulls last, m.name), '[]'::jsonb)
    into v_rows
  from (
    select g.id as guest_id,
           g.name,
           coalesce(g.total_stays, 0) as stay_count,
           to_char(g.last_stay_date, 'YYYY-MM') as last_stay_month,
           right(regexp_replace(coalesce(g.phone, ''), '\D', '', 'g'), 4) as phone_last4,
           -- the DIRECT: mirror rows of our own bookings are not Airbnb stays
           case when exists (select 1 from public.airbnb_reservations r where r.guest_id = g.id and r.source is distinct from 'direct'
                                and coalesce(r.confirmation_code, '') not like 'DIRECT:%') then 'Airbnb' else 'Direct' end as channel,
           g.last_stay_date,
           case when public.guest_name_key(g.name) like v_first || '%' then 0 else 1 end as rk
      from public.guests g
      left join public.guest_profile_details d on d.guest_id = g.id
     where g.property_id = p_property_id
       and coalesce(g.is_active, true)
       and ( (v_phone and regexp_replace(coalesce(g.phone, ''), '\D', '', 'g') like '%' || v_digits || '%')
          or (not v_phone and (public.guest_name_key(g.name) like v_q || '%'
                               or public.guest_name_key(d.display_name) like v_q || '%')) )
     order by rk, g.last_stay_date desc nulls last, g.name
     limit 5
  ) m;
  return jsonb_build_object('ok', true, 'outcome', 'matches', 'matches',
    (select coalesce(jsonb_agg(e - 'last_stay_date' - 'rk'), '[]'::jsonb) from jsonb_array_elements(v_rows) e));
end;
$$;
revoke all on function public.staff_guest_match_v1(uuid, text) from public, anon, authenticated, service_role;
grant execute on function public.staff_guest_match_v1(uuid, text) to authenticated;

create or replace function public.staff_guest_prefill_v1(p_property_id uuid, p_guest_id uuid)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  g record;
begin
  if p_property_id is null or p_guest_id is null
     or not coalesce(public.current_staff_authorized('approve_payment', p_property_id), false)
     or coalesce(public._folio_role_v1(p_property_id, 'approve_payment'), '') not in ('owner', 'admin') then
    return jsonb_build_object('ok', false, 'outcome', 'denied');
  end if;
  select id, name, phone, email into g
    from public.guests
   where id = p_guest_id and property_id = p_property_id and coalesce(is_active, true);
  if not found then
    return jsonb_build_object('ok', false, 'outcome', 'not_found');
  end if;
  insert into public.guest_prefill_log (property_id, guest_id, actor) values (p_property_id, g.id, auth.uid());
  return jsonb_build_object('ok', true, 'outcome', 'prefill', 'name', g.name, 'phone', g.phone, 'email', g.email);
end;
$$;
revoke all on function public.staff_guest_prefill_v1(uuid, uuid) from public, anon, authenticated, service_role;
grant execute on function public.staff_guest_prefill_v1(uuid, uuid) to authenticated;
