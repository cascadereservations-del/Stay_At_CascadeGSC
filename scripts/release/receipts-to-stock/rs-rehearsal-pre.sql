-- rs-rehearsal-pre.sql: for the rehearsal copy ONLY (CASCADE_REHEARSAL_PRE_SQL of migration-rehearsal-on-host.sh: after the restore, before the migration). Never on live.
-- The backup has no grants and no auth schema: give the two auth.users columns the release reads, and the live grants of the five functions the undo restates.
alter table auth.users add column if not exists raw_app_meta_data jsonb, add column if not exists raw_user_meta_data jsonb;
revoke all on function public.s_inventory_receipt_confirm_core_v1(uuid,jsonb,date,text,boolean), public.s_d479_scan_post_core_v1(uuid,jsonb,jsonb,text,boolean), public.inventory_receipt_undo_v1(uuid),
  public.inventory_receipt_draft_v1(uuid), public.receipt_scan_undo_v1(uuid,text) from public, anon, authenticated, service_role;
grant execute on function public.inventory_receipt_undo_v1(uuid), public.inventory_receipt_draft_v1(uuid), public.receipt_scan_undo_v1(uuid,text) to authenticated;
create schema zz_rs;
create function zz_rs.lines() returns setof text language sql stable as $l$
select 'I items ' || count(*) || ' on hand ' || coalesce(sum(qty_on_hand), 0) || ' row ' || md5(coalesce(string_agg(to_jsonb(x)::text, ',' order by x.id::text), '')) from public.inventory_items x
union all select 'U purchases ' || count(*) || ' row ' || md5(coalesce(string_agg(to_jsonb(x)::text, ',' order by x.id::text), '')) from public.inventory_purchases x
union all select 'V movements ' || count(*) || ' row ' || md5(coalesce(string_agg(to_jsonb(x)::text, ',' order by x.id::text), '')) from public.inventory_stock_movements x
union all select 'R drafts ' || count(*) || ' row ' || md5(coalesce(string_agg((to_jsonb(x) - 'order_no' - 'tracking_no' - 'photo_sha256')::text, ',' order by x.id::text), '')) from public.inventory_receipt_drafts x
union all select 'A matches ' || count(*) || ' row ' || md5(coalesce(string_agg((to_jsonb(x) - 'forgotten_at' - 'pack_read')::text, ',' order by x.id::text), '')) from public.receipt_item_aliases x
union all select 'T transactions ' || count(*) || ' row ' || md5(coalesce(string_agg(to_jsonb(x)::text, ',' order by x.id::text), '')) from public.transactions x
$l$;
create function zz_rs.fp() returns text language sql stable as $f$ select md5(concat_ws('|',
  (select string_agg(p.oid::regprocedure::text || ':' || md5(replace(pg_get_functiondef(p.oid), chr(13), '')) || ':' || coalesce(p.proacl::text, '-'), ',' order by p.oid::regprocedure::text)
     from pg_proc p where p.pronamespace = 'public'::regnamespace and p.prokind in ('f', 'p')
       and not exists (select 1 from pg_depend x where x.classid = 'pg_proc'::regclass and x.objid = p.oid and x.deptype = 'e')),
  (select string_agg(c.relname || ':' || c.relkind::text || ':' || c.relrowsecurity::text || ':' || coalesce(c.relacl::text, '-'), ',' order by c.relname)
     from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'v', 'm', 'p', 'S')
       and not exists (select 1 from pg_depend x where x.classid = 'pg_class'::regclass and x.objid = c.oid and x.deptype = 'e')),
  -- the release's five nullable columns are left out: the undo keeps them on purpose
  (select string_agg(table_name || '.' || column_name || ':' || data_type || ':' || coalesce(column_default, '-') || ':' || is_nullable, ',' order by table_name, column_name)
     from information_schema.columns where table_schema = 'public'
       and not (table_name = 'inventory_receipt_drafts' and column_name in ('order_no', 'tracking_no', 'photo_sha256')) and not (table_name = 'receipt_item_aliases' and column_name in ('forgotten_at', 'pack_read'))
       and not exists (select 1 from pg_depend x where x.classid = 'pg_class'::regclass and x.objid = ('public.' || quote_ident(table_name))::regclass and x.deptype = 'e')),
  (select string_agg(indexdef, ',' order by indexname) from pg_indexes where schemaname = 'public'),
  (select string_agg(tablename || ':' || policyname || ':' || permissive || ':' || array_to_string(roles, '+') || ':' || cmd || ':' || coalesce(qual, '-') || ':' || coalesce(with_check, '-'), ',' order by tablename, policyname)
     from pg_policies where schemaname = 'public'),
  (select string_agg(t.tgrelid::regclass::text || ':' || t.tgname || ':' || md5(pg_get_triggerdef(t.oid)), ',' order by t.tgrelid::regclass::text, t.tgname)
     from pg_trigger t join pg_class c on c.oid = t.tgrelid where c.relnamespace = 'public'::regnamespace and not t.tgisinternal),
  (select string_agg(version, ',' order by version) from supabase_migrations.schema_migrations)
)) $f$;
create table zz_rs.before_lines as select zz_rs.lines() l;
create table zz_rs.before_fp as select zz_rs.fp() fp;
