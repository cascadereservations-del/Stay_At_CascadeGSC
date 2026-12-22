-- stay_times_fees_20270117: read-only generator of the rehearsal ACL replay. Runs on PRODUCTION inside
-- "begin transaction read only; ... rollback;" (Release-StayTimesFees.ps1 step 2 adds the wrapper). Selects only: no writes.
--
-- Why: the backup is pg_dump --no-acl and the rehearsal restores it --no-owner, so the copy has no grants at all and every
-- function is open to PUBLIC. The pgTAP suites assert production's exact grants (service_role only, authenticated only,
-- read-only tables), so the copy must carry production's real privileges, not an approximation.
--
-- Output: one line per statement, "ACLSQL|<statement>", in the order they must run, then "ACLN|<kind>|<count>" per kind and
-- "ACLEND|<total statements>". The release script keeps only those lines, checks every statement's shape, and writes them
-- after s136_pre_grants.sql into the run folder's rehearsal pre-SQL. Grants only: no data, no secrets.
--
-- Modelled, for schema public and the client roles PUBLIC, anon, authenticated, service_role (the only roles the suites test):
--   1. roles anon, authenticated, service_role (created NOLOGIN on the copy if absent)
--   2. schema public: USAGE / CREATE (pg_namespace.nspacl)
--   3. every function, procedure and aggregate: EXECUTE (pg_proc.proacl; NULL = the built-in default, PUBLIC execute)
--   4. every table, view, materialized view, foreign table and sequence (pg_class.relacl; NULL = owner only)
--   5. column privileges (pg_attribute.attacl)
--   6. default privileges of the role that applies migrations (current_user here, the same login apply-release-on-host.sh
--      uses), so objects the migration creates start with production's defaults before the migration's own GRANT/REVOKE.
-- Each object kind is first revoked from all four roles, then granted exactly what aclexplode shows. Per-object grants come
-- wrapped in a do block that skips (with a warning) an object missing on the copy.
-- Owner privileges are not replayed: on the copy every object is owned by the rehearsal superuser.

set local search_path = pg_catalog;

with
client(oid, name) as (
  select 0::oid, 'public'
  union all
  select r.oid, quote_ident(r.rolname) from pg_roles r where r.rolname in ('anon', 'authenticated', 'service_role')
),
pub as (select 'public'::regnamespace::oid as oid),
-- 2. schema public
sch as (
  select 20 as k, 0 as o, 'revoke all on schema public from public, anon, authenticated, service_role;' as s
  union all
  select 21, 0, format('grant %s on schema public to %s%s;', string_agg(a.privilege_type, ', ' order by a.privilege_type), c.name,
                       case when a.is_grantable then ' with grant option' else '' end)
    from pg_namespace n, pub, aclexplode(coalesce(n.nspacl, acldefault('n', n.nspowner))) a join client c on c.oid = a.grantee
   where n.oid = pub.oid
   group by c.name, a.is_grantable
),
-- 3. routines
fn as (
  select 30 as k, 0 as o, 'revoke all on all routines in schema public from public, anon, authenticated, service_role;' as s
  union all
  select 31, 0, format('grant execute on routine %s to %s%s;', p.oid::regprocedure, c.name,
                       case when a.is_grantable then ' with grant option' else '' end)
    from pg_proc p join pub on p.pronamespace = pub.oid,
         aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a join client c on c.oid = a.grantee
   where a.privilege_type = 'EXECUTE'
),
-- 4. relations
rel as (
  select 40 as k, 0 as o, 'revoke all on all tables in schema public from public, anon, authenticated, service_role;' as s
  union all
  select 40, 1, 'revoke all on all sequences in schema public from public, anon, authenticated, service_role;'
  union all
  select 41, 0, format('grant %s on %s %s to %s%s;', string_agg(a.privilege_type, ', ' order by a.privilege_type),
                       case when cl.relkind = 'S' then 'sequence' else 'table' end, cl.oid::regclass, c.name,
                       case when a.is_grantable then ' with grant option' else '' end)
    from pg_class cl join pub on cl.relnamespace = pub.oid,
         aclexplode(coalesce(cl.relacl, acldefault(case when cl.relkind = 'S' then 's' else 'r' end::"char", cl.relowner))) a
         join client c on c.oid = a.grantee
   where cl.relkind in ('r', 'p', 'v', 'm', 'f', 'S')
   group by cl.oid, cl.relkind, c.name, a.is_grantable
),
-- 5. columns
col as (
  select 50 as k, 0 as o, format('grant %s on table %s to %s%s;',
                       string_agg(format('%s (%I)', a.privilege_type, att.attname), ', ' order by att.attnum, a.privilege_type),
                       cl.oid::regclass, c.name, case when a.is_grantable then ' with grant option' else '' end) as s
    from pg_class cl join pub on cl.relnamespace = pub.oid
         join pg_attribute att on att.attrelid = cl.oid and att.attnum > 0 and not att.attisdropped and att.attacl is not null,
         aclexplode(att.attacl) a join client c on c.oid = a.grantee
   where cl.relkind in ('r', 'p', 'v', 'm', 'f')
   group by cl.oid, c.name, a.is_grantable
),
-- 6. default privileges of the migration role: schema-scoped entries add to the global ones; a global entry replaces the
-- built-in default for its object type, so it is replayed as revoke-then-grant.
dp as (
  select 60 + case when d.defaclnamespace = 0 then 0 else 1 end as k, 0 as o,
         format('alter default privileges%s revoke all on %s from public, anon, authenticated, service_role;',
                case when d.defaclnamespace = 0 then '' else ' in schema public' end, t.word) as s
    from pg_default_acl d
    join (values ('r'::"char", 'tables'), ('S'::"char", 'sequences'), ('f'::"char", 'functions'), ('T'::"char", 'types'), ('n'::"char", 'schemas')) t(code, word)
      on t.code = d.defaclobjtype
   where d.defaclrole = current_user::regrole and d.defaclnamespace = 0
  union all
  select 60 + case when d.defaclnamespace = 0 then 0 else 1 end, 1,
         format('alter default privileges%s grant %s on %s to %s%s;',
                case when d.defaclnamespace = 0 then '' else ' in schema public' end,
                string_agg(a.privilege_type, ', ' order by a.privilege_type), t.word, c.name,
                case when a.is_grantable then ' with grant option' else '' end)
    from pg_default_acl d
    join (values ('r'::"char", 'tables'), ('S'::"char", 'sequences'), ('f'::"char", 'functions'), ('T'::"char", 'types'), ('n'::"char", 'schemas')) t(code, word)
      on t.code = d.defaclobjtype,
         aclexplode(d.defaclacl) a join client c on c.oid = a.grantee
   where d.defaclrole = current_user::regrole and (d.defaclnamespace = 0 or d.defaclnamespace = 'public'::regnamespace)
   group by d.defaclnamespace, t.word, c.name, a.is_grantable
),
-- 2b/4b. storage: the schema and the two tables the suites read as a client role (audit_dec22_fixes reads storage.objects).
stg as (
  select 21 as k, 1 as o, format('grant %s on schema storage to %s%s;', string_agg(a.privilege_type, ', ' order by a.privilege_type), c.name,
                       case when a.is_grantable then ' with grant option' else '' end) as s
    from pg_namespace n, aclexplode(coalesce(n.nspacl, acldefault('n', n.nspowner))) a join client c on c.oid = a.grantee
   where n.nspname = 'storage'
   group by c.name, a.is_grantable
  union all
  select 41, 1, format('grant %s on table %s to %s%s;', string_agg(a.privilege_type, ', ' order by a.privilege_type), cl.oid::regclass, c.name,
                       case when a.is_grantable then ' with grant option' else '' end)
    from pg_class cl join pg_namespace n on n.oid = cl.relnamespace and n.nspname = 'storage',
         aclexplode(coalesce(cl.relacl, acldefault('r', cl.relowner))) a join client c on c.oid = a.grantee
   where cl.relname in ('objects', 'buckets')
   group by cl.oid, c.name, a.is_grantable
),
roles(k, o, s) as (
  select 10, 0, 'do $acl$ declare r text; begin foreach r in array array[''anon'', ''authenticated'', ''service_role''] loop if not exists (select 1 from pg_roles where rolname = r) then execute format(''create role %I nologin noinherit'', r); end if; end loop; end $acl$;'
),
raw as (
  select * from roles union all select * from sch union all select * from fn union all select * from rel
  union all select * from col union all select * from dp union all select * from stg
),
-- A grant on one object (routine, relation, column) is skipped with a warning if that object did not come back in the copy's
-- restore, instead of stopping the rehearsal. That only ever leaves the copy stricter: everything was revoked first.
allrows as (
  select k, o, case when k in (31, 41, 50)
                    then 'do $g$ begin ' || s || ' exception when undefined_function or undefined_table or undefined_column or undefined_object or invalid_schema_name'
                         || ' then raise warning ''acl replay skipped (not on the copy): %'', sqlerrm; end $g$;'
                    else s end as s
    from raw
)
select line from (
  select 1 as part, k, o, s, 'ACLSQL|' || s as line from allrows
  union all
  select 2, kind_k, 0, '', 'ACLN|' || kind || '|' || n
    from (select k / 10 as kind_k, case k / 10 when 1 then 'roles' when 2 then 'schema' when 3 then 'routines' when 4 then 'relations'
                 when 5 then 'columns' else 'default_privileges' end as kind, count(*) as n from allrows group by k / 10) x
  union all
  select 3, 0, 0, '', 'ACLEND|' || (select count(*) from allrows)
) z
order by part, k, o, s;
