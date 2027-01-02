-- live-grants.sql: read-only. Prints the live rights of anon, authenticated, service_role and public in schema public as statements for a practice copy.
-- The backup is taken with --no-acl, so without this every test of who may use what fails on a copy, and a real fault can hide among them.
--   bash scripts/migrations/run-sql-on-host.sh scripts/recovery/p6/live-grants.sql | grep '^do ' > live-grants.local.sql
--   CASCADE_REHEARSAL_PRE_SQL=live-grants.local.sql bash scripts/recovery/p6/migration-rehearsal-on-host.sh <backup> <contract> <suites>
-- Make it fresh for each rehearsal and do not commit it. An object that is newer than the backup gives a warning there, not a stop.
-- shortcut: no default privileges for objects a migration creates; add them when a suite must prove a forgotten revoke.
begin transaction read only;
\pset format unaligned
\pset tuples_only on
\pset pager off
with r as (select oid, rolname::text as name from pg_roles where rolname in ('anon', 'authenticated', 'service_role') union all select 0::oid, 'public'),
o as (
  select 1 as n, 'function ' || p.oid::regprocedure as obj, '' as col, coalesce(p.proacl, acldefault('f', p.proowner)) as acl
    from pg_proc p where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
     and not exists (select 1 from pg_depend x where x.classid = 'pg_proc'::regclass and x.objid = p.oid and x.deptype = 'e')
  union all
  select 2, case c.relkind when 'S' then 'sequence ' else 'table ' end || c.oid::regclass, '', c.relacl
    from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'v', 'm', 'p', 'S')
     and not exists (select 1 from pg_depend x where x.classid = 'pg_class'::regclass and x.objid = c.oid and x.deptype = 'e')
  union all
  select 3, 'table ' || c.oid::regclass, ' (' || quote_ident(a.attname) || ')', a.attacl
    from pg_class c join pg_attribute a on a.attrelid = c.oid and not a.attisdropped and a.attacl is not null where c.relnamespace = 'public'::regnamespace
),
s as (
  select o.n, o.obj, o.col,
         -- revoking a table's rights also takes back its column rights, so the columns come after the tables and need no revoke
         case when o.n < 3 then 'revoke all on ' || o.obj || ' from public, anon, authenticated, service_role; ' else '' end
         || coalesce((select string_agg('grant ' || g.privilege_type || o.col || ' on ' || o.obj || ' to ' || r.name || ';', ' ' order by r.name, g.privilege_type)
                        from aclexplode(o.acl) g join r on r.oid = g.grantee), '') as body
    from o
)
select 'do ' || quote_literal('begin ' || body || ' exception when undefined_function or undefined_table or undefined_column or undefined_object then raise warning '
       || quote_literal('not on this copy: %') || ', ' || quote_literal(obj || col) || '; end') || ';'
  from s where body <> '' order by n, obj, col;
select 'do ' || quote_literal('begin alter role service_role bypassrls; end') || ';' from pg_roles where rolname = 'service_role' and rolbypassrls;
rollback;
