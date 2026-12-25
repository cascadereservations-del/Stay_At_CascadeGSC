-- structure.sql: read-only. The structure of the live database, one line for each object, so a comparison names what differs. No row data.
-- Run it before a release and after its undo (and on the practice copy) and compare the two files with diff: no line, or only the lines the RUN file names
-- as staying on purpose. Use this file; do not copy it into a release folder.
-- Function text is compared without line-ending characters: a file sent from a Windows folder leaves them in the live text, the undo may not. On 25 Dec 2026
-- the receipts practice run stopped on exactly that, with the same code before and after.
begin transaction read only;
\pset format unaligned
\pset tuples_only on
\pset pager off
select 'function ' || p.oid::regprocedure || ' ' || md5(replace(pg_get_functiondef(p.oid), chr(13), '')) || ' owner ' || p.proowner::regrole || ' rights ' || md5(coalesce(p.proacl::text, '-'))
  from pg_proc p where p.pronamespace = 'public'::regnamespace and p.prokind in ('f', 'p')
   and not exists (select 1 from pg_depend x where x.classid = 'pg_proc'::regclass and x.objid = p.oid and x.deptype = 'e') order by p.oid::regprocedure::text collate "C";
select 'relation ' || c.relname || ' ' || c.relkind::text || ' rls ' || c.relrowsecurity || ' forced ' || c.relforcerowsecurity || ' owner ' || c.relowner::regrole || ' options ' || coalesce(c.reloptions::text, '-') || ' rights ' || md5(coalesce(c.relacl::text, '-'))
       || case when c.relkind in ('v', 'm') then ' ' || md5(replace(pg_get_viewdef(c.oid), chr(13), '')) else '' end
  from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'v', 'm', 'p', 'S')
   and not exists (select 1 from pg_depend x where x.classid = 'pg_class'::regclass and x.objid = c.oid and x.deptype = 'e') order by c.relname collate "C";
select 'column ' || c.relname || '.' || a.attname || ' ' || format_type(a.atttypid, a.atttypmod) || case when a.attnotnull then ' not null' else '' end
       || ' default ' || coalesce(md5(replace(pg_get_expr(d.adbin, d.adrelid), chr(13), '')), '-') || coalesce(' rights ' || md5(a.attacl::text), '')
  from pg_class c join pg_attribute a on a.attrelid = c.oid and a.attnum > 0 and not a.attisdropped left join pg_attrdef d on d.adrelid = c.oid and d.adnum = a.attnum
 where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'v', 'm', 'p')
   and not exists (select 1 from pg_depend x where x.classid = 'pg_class'::regclass and x.objid = c.oid and x.deptype = 'e') order by c.relname collate "C", a.attname collate "C";
select 'constraint ' || k.conrelid::regclass || ' ' || k.conname || ' ' || md5(replace(pg_get_constraintdef(k.oid), chr(13), ''))
  from pg_constraint k where k.connamespace = 'public'::regnamespace and k.conrelid <> 0 order by k.conrelid::regclass::text collate "C", k.conname collate "C";
select 'index ' || indexname || ' ' || md5(replace(indexdef, chr(13), '')) from pg_indexes where schemaname = 'public' order by indexname collate "C";
select 'policy ' || schemaname || '.' || tablename || ' ' || policyname || ' ' || md5(replace(concat_ws(' ', permissive, roles::text, cmd, coalesce(qual, '-'), coalesce(with_check, '-')), chr(13), ''))
  from pg_policies order by schemaname collate "C", tablename collate "C", policyname collate "C";
select 'trigger ' || t.tgrelid::regclass || ' ' || t.tgname || ' ' || t.tgenabled::text || ' ' || md5(replace(pg_get_triggerdef(t.oid), chr(13), ''))
  from pg_trigger t join pg_class c on c.oid = t.tgrelid where not t.tgisinternal order by t.tgrelid::regclass::text collate "C", t.tgname collate "C";
select 'enum ' || t.typname || ' ' || string_agg(e.enumlabel, ', ' order by e.enumsortorder) from pg_type t join pg_enum e on e.enumtypid = t.oid
 where t.typnamespace = 'public'::regnamespace group by t.typname order by t.typname collate "C";
-- the scheduled jobs; a practice copy has no scheduler, so the table is only named inside the text
select unnest(xpath('//l/text()', case when to_regclass('cron.job') is null then '<x/>'::xml else query_to_xml(
  'select ''job '' || coalesce(jobname, ''-'') || '' '' || schedule || '' active '' || active || '' '' || md5(replace(command, chr(13), '''')) as l from cron.job order by 1', true, false, '') end))::text;
select 'change ' || version || ' ' || coalesce(name, '-') from supabase_migrations.schema_migrations order by version collate "C";
rollback;
