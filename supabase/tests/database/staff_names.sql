-- Release staff_names_20270122 (Staff 3.8.1): staff_names_v1 gives every staff role of the house the display names of its owner, admin, cleaner and laundry accounts, and nothing else.
-- Synthetic fixtures only (uuids 51410000-..., names "Zz SN ..."); everything rolls back. Fixtures and table reads run as the owner role; only the RPC calls run as the staff roles.
--   Houses: b1 (main), b2 (another house). Staff: 01 owner, 02 admin of b1, 03 finance, 04 cleaner, 05 laundry, 06 maintenance, 08 inspector (all b1), 09 admin of b2 only,
--   10 cleaner of b1 with no display_name, 11 laundry of b1 disabled.
begin;
select plan(18);

grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;

create function pg_temp.claims(p_uid uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated', 'aal', 'aal1', 'iat', 1790000000)::text, true);
$$;
grant execute on function pg_temp.claims(uuid) to public;
create function pg_temp.as_user(p_uid uuid) returns void language sql as $$
  select pg_temp.claims(p_uid), set_config('role', 'authenticated', true);
$$;
grant execute on function pg_temp.as_user(uuid) to public;
create function pg_temp.as_anon() returns void language sql as $$
  select set_config('request.jwt.claims', '{"role": "anon"}', true), set_config('role', 'anon', true);
$$;
grant execute on function pg_temp.as_anon() to public;
create function pg_temp.try(p text) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  execute p into r;
  return coalesce(r, 'null'::jsonb);
exception when others then
  return jsonb_build_object('err', sqlstate, 'msg', sqlerrm);
end $f$;
create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('51410000-0000-4000-8000-0000000000' || p)::uuid $$;
grant execute on function pg_temp.try(text), pg_temp.id(text) to public;
create temp table _t(k text primary key, v jsonb);
grant all on _t to public;

-- Contract
select has_function('public', 'staff_names_v1', array['uuid'], 'staff_names_v1 has the contract signature');
select ok(has_function_privilege('authenticated', 'public.staff_names_v1(uuid)', 'execute') and not has_function_privilege('anon', 'public.staff_names_v1(uuid)', 'execute'),
  'staff_names_v1: signed-in staff yes, anon no');
select is((select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = 'public.staff_names_v1(uuid)'::regprocedure), '4eedd4409f2df0012f41eb9d782f67b5',
  'staff_names_v1 is the release body');

-- Fixtures
insert into auth.users(id, email, raw_user_meta_data) select pg_temp.id(lpad(n::text, 2, '0')), 'zzsn-u' || n || '@example.com',
  case n when 1 then '{"display_name": "Zz SN Owner"}' when 2 then '{"display_name": "Zz SN Admin"}' when 3 then '{"display_name": "Zz SN Finance"}'
         when 4 then '{"display_name": "Zz SN Cleaner"}' when 5 then '{"display_name": "Mama Zz Laundry"}' when 6 then '{"display_name": "Zz SN Fixer"}'
         when 8 then '{"display_name": "Zz SN Inspector"}' when 9 then '{"display_name": "Zz SN Other Admin"}' when 11 then '{"display_name": "Zz SN Gone"}' else '{}' end::jsonb
  from generate_series(1, 11) n where n <> 7;
insert into public.properties(id, name, is_active) values (pg_temp.id('b1'), 'Zz SN House', true), (pg_temp.id('b2'), 'Zz SN Other House', true);
insert into public.staff_access_profiles(user_id, role) values (pg_temp.id('01'), 'owner'), (pg_temp.id('02'), 'admin'), (pg_temp.id('03'), 'finance'), (pg_temp.id('04'), 'cleaner'),
  (pg_temp.id('05'), 'laundry'), (pg_temp.id('06'), 'maintenance'), (pg_temp.id('08'), 'inspector'), (pg_temp.id('09'), 'admin'), (pg_temp.id('10'), 'cleaner'), (pg_temp.id('11'), 'laundry');
update public.staff_access_profiles set disabled_at = now() where user_id = pg_temp.id('11');
insert into public.staff_property_access(user_id, property_id) select pg_temp.id(x), pg_temp.id('b1') from unnest(array['01','02','03','04','05','06','08','10','11']) x;
insert into public.staff_property_access(user_id, property_id) values (pg_temp.id('09'), pg_temp.id('b2'));

-- Calls
select pg_temp.as_user(pg_temp.id('04'));
insert into _t values ('cln', pg_temp.try($$select public.staff_names_v1('51410000-0000-4000-8000-0000000000b1')$$));
select pg_temp.as_user(pg_temp.id('05'));
insert into _t values ('lau', pg_temp.try($$select public.staff_names_v1('51410000-0000-4000-8000-0000000000b1')$$));
select pg_temp.as_user(pg_temp.id('03'));
insert into _t values ('fin', pg_temp.try($$select public.staff_names_v1('51410000-0000-4000-8000-0000000000b1')$$));
select pg_temp.as_user(pg_temp.id('06'));
insert into _t values ('mnt', pg_temp.try($$select public.staff_names_v1('51410000-0000-4000-8000-0000000000b1')$$));
select pg_temp.as_user(pg_temp.id('02'));
insert into _t values ('adm', pg_temp.try($$select public.staff_names_v1('51410000-0000-4000-8000-0000000000b1')$$));
select pg_temp.as_user(pg_temp.id('09'));
insert into _t values ('oth', pg_temp.try($$select public.staff_names_v1('51410000-0000-4000-8000-0000000000b1')$$));
select pg_temp.as_user(pg_temp.id('11'));
insert into _t values ('gone', pg_temp.try($$select public.staff_names_v1('51410000-0000-4000-8000-0000000000b1')$$));
select pg_temp.as_anon();
insert into _t values ('anon', pg_temp.try($$select public.staff_names_v1('51410000-0000-4000-8000-0000000000b1')$$));
reset role;

select is((select v from _t where k = 'cln'), '{"ok": true, "staff": [{"role": "admin", "label": "Zz SN Admin"}, {"role": "cleaner", "label": "Zz SN Cleaner"},
  {"role": "laundry", "label": "Mama Zz Laundry"}, {"role": "owner", "label": "Zz SN Owner"}]}'::jsonb, 'the cleaner reads the four names of the house');
select ok((select v ->> 'ok' = 'true' and jsonb_array_length(v -> 'staff') = 4 from _t where k = 'cln'), 'four rows for the cleaner');
select is((select v from _t where k = 'lau'), (select v from _t where k = 'cln'), 'laundry reads the same names');
select is((select v from _t where k = 'fin'), (select v from _t where k = 'cln'), 'finance reads the same names');
select is((select v from _t where k = 'mnt'), (select v from _t where k = 'cln'), 'maintenance reads the same names');
select is((select v from _t where k = 'adm'), (select v from _t where k = 'cln'), 'the admin reads the same names');
select ok((select not exists (select 1 from jsonb_array_elements(v -> 'staff') e where (select array_agg(k order by k) from jsonb_object_keys(e) k) <> array['label', 'role']) from _t where k = 'cln'),
  'each row carries role and label only');
select ok((select v::text !~ 'example\.com|51410000' from _t where k = 'cln'), 'no email and no user id leaves the function');
select ok((select v::text !~ 'Fixer|Inspector|Finance' from _t where k = 'cln'), 'maintenance, inspector and finance accounts are not listed');
select ok((select v::text !~ 'Gone' from _t where k = 'cln'), 'a disabled account is not listed');
select ok((select v::text !~ 'Other Admin' from _t where k = 'cln'), 'an admin of another house is not listed');
select is((select v ->> 'err' from _t where k = 'oth'), '42501', 'an admin of another house cannot read this house');
select is((select v ->> 'err' from _t where k = 'gone'), '42501', 'a disabled account cannot read it');
select ok((select v ? 'err' from _t where k = 'anon'), 'anon cannot call it');
select is((select count(*)::int from public.staff_access_profiles where user_id = pg_temp.id('10')), 1, 'the cleaner with no display_name exists but is left out (4 rows above)');

select * from finish();
rollback;
