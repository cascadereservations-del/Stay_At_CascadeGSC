-- ledger.sql: read-only. The list of database changes that are live, for early-checks.sh. Numbers and names only.
begin transaction read only;
\pset format unaligned
\pset tuples_only on
\pset pager off
select 'V ' || version || ' ' || coalesce(nullif(name, ''), '-') from supabase_migrations.schema_migrations order by version;
select 'END ' || count(*) from supabase_migrations.schema_migrations;
rollback;
