-- dn-schema.sql (copy of door-codes-smart/ds-schema.sql): read-only. One line, "S schema <hash>", a fingerprint of the public schema (functions with their code and grants, tables, columns,
-- indexes, policies, triggers; objects of extensions such as pgTAP left out), the settings keys, the migration ledger, and the job heartbeats (the pg_cron job is in dn-state.sql).
-- Equal before the release and after UNDO = the database is back as it was. It prints no row data, no names, no codes.
-- Rehearsed: dn_rehearsal.sql runs the same query before the change and after the undo on the restored copy.
begin transaction read only;
\pset format unaligned
\pset tuples_only on
\pset pager off
select 'S schema ' || md5(concat_ws('|',
  (select string_agg(p.oid::regprocedure::text || ':' || md5(replace(pg_get_functiondef(p.oid), chr(13), '')) || ':' || coalesce(p.proacl::text, '-'), ',' order by p.oid::regprocedure::text)
     from pg_proc p where p.pronamespace = 'public'::regnamespace and p.prokind in ('f', 'p')
       and not exists (select 1 from pg_depend x where x.classid = 'pg_proc'::regclass and x.objid = p.oid and x.deptype = 'e')),
  (select string_agg(c.relname || ':' || c.relkind::text || ':' || c.relrowsecurity::text || ':' || coalesce(c.relacl::text, '-'), ',' order by c.relname)
     from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'v', 'm', 'p', 'S')
       and not exists (select 1 from pg_depend x where x.classid = 'pg_class'::regclass and x.objid = c.oid and x.deptype = 'e')),
  (select string_agg(table_name || '.' || column_name || ':' || data_type || ':' || coalesce(column_default, '-') || ':' || is_nullable, ',' order by table_name, column_name)
     from information_schema.columns where table_schema = 'public'
       and not exists (select 1 from pg_depend x where x.classid = 'pg_class'::regclass and x.objid = ('public.' || quote_ident(table_name))::regclass and x.deptype = 'e')),
  (select string_agg(indexdef, ',' order by indexname) from pg_indexes where schemaname = 'public'),
  (select string_agg(tablename || ':' || policyname || ':' || permissive || ':' || array_to_string(roles, '+') || ':' || cmd || ':' || coalesce(qual, '-') || ':' || coalesce(with_check, '-'), ',' order by tablename, policyname)
     from pg_policies where schemaname = 'public'),
  (select string_agg(t.tgrelid::regclass::text || ':' || t.tgname || ':' || md5(pg_get_triggerdef(t.oid)), ',' order by t.tgrelid::regclass::text, t.tgname)
     from pg_trigger t join pg_class c on c.oid = t.tgrelid where c.relnamespace = 'public'::regnamespace and not t.tgisinternal),
  (select string_agg(key, ',' order by key) from public.app_settings),
  (select string_agg(version, ',' order by version) from supabase_migrations.schema_migrations),
  (select string_agg(job_name, ',' order by job_name) from public.job_heartbeats)
));
rollback;
