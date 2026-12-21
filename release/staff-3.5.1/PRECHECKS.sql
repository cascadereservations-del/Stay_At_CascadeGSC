-- s139_prep_list_changed_20270116: read-only pre-checks for production, run BEFORE applying
-- supabase/migrations/20270116000000_s139_prep_list_changed.sql (Stay_At_CascadeGSC PR #89). Selects only: no writes.
-- One row per check: name, ok, detail. Every row must be ok = true before the apply (8 rows).

with checks(seq, name, ok, detail) as (
  select 1, 's138 is applied (ledger 20270115000000)',
         exists (select 1 from supabase_migrations.schema_migrations where version = '20270115000000'), 'Staff 3.5.0 database part'
  union all
  select 2, 's139 is not applied yet (ledger 20270116000000)',
         not exists (select 1 from supabase_migrations.schema_migrations where version = '20270116000000'), 'no ledger row'
  union all
  select 3, 'marker s139_release_objects does not exist', to_regclass('public.s139_release_objects') is null, coalesce(to_regclass('public.s139_release_objects')::text, 'absent')
  union all
  select 4, 'prep_list_changed_v1 does not exist', to_regprocedure('public.prep_list_changed_v1(uuid,text,text)') is null, coalesce(to_regprocedure('public.prep_list_changed_v1(uuid,text,text)')::text, 'absent')
  union all
  select 5, 'staff_prep_tick_v1 is the s137 body',
         coalesce((select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = to_regprocedure('public.staff_prep_tick_v1(text,text,boolean)')), 'missing') = 'db84adc42733cda7ead36d2dc874c736',
         'md5 ' || coalesce((select md5(replace(p.prosrc, E'\r', '')) from pg_proc p where p.oid = to_regprocedure('public.staff_prep_tick_v1(text,text,boolean)')), 'missing')
  union all
  select 6, 'supply_reminders kind check allows item_request_new',
         coalesce((select pg_get_constraintdef(k.oid) ~ 'item_request_new' from pg_constraint k where k.conrelid = 'public.supply_reminders'::regclass and k.conname = 'supply_reminders_kind_check'), false), 'supply_reminders_kind_check'
  union all
  select 7, 'helper functions exist',
         (select bool_and(to_regprocedure(s) is not null) from unnest(array['public.current_staff_authorized(text,uuid)', 'public.staff_redact_v1(text)', 'public.supply_push_v1(uuid[])',
           'public.supply_push_due_v1(timestamp with time zone)', 'public.s137_role_v1()', 'public.s137_stay_v1(uuid,text)']) s),
         coalesce((select string_agg(s, ', ') from unnest(array['public.current_staff_authorized(text,uuid)', 'public.staff_redact_v1(text)', 'public.supply_push_v1(uuid[])',
           'public.supply_push_due_v1(timestamp with time zone)', 'public.s137_role_v1()', 'public.s137_stay_v1(uuid,text)']) s where to_regprocedure(s) is null), 'all present')
  union all
  select 8, 'supply_reminders has the s137 event columns',
         (select count(*) = 8 from information_schema.columns c where c.table_schema = 'public' and c.table_name = 'supply_reminders'
            and c.column_name in ('ref', 'request_id', 'sent_by', 'push_due_at', 'audience_roles', 'skip_user', 'push_title', 'push_body')),
         (select count(*)::text || ' of 8 columns' from information_schema.columns c where c.table_schema = 'public' and c.table_name = 'supply_reminders'
            and c.column_name in ('ref', 'request_id', 'sent_by', 'push_due_at', 'audience_roles', 'skip_user', 'push_title', 'push_body'))
)
select name, ok, detail from checks order by seq;
