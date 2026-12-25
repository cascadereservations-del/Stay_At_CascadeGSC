-- dn-rehearsal-pre.sql: for the rehearsal copy ONLY (CASCADE_REHEARSAL_PRE_SQL of migration-rehearsal-on-host.sh: it runs after the restore and before
-- the migration). Copy of door-codes-smart/ds-rehearsal-pre.sql (schema zz_dn_rehearsal): it keeps the schema fingerprint (dn-schema.sql), the N to D
-- comparison lines (dn-snapshot.sql), every door code row's own fields, the alert reason check and the stays with a code change in the last day of the
-- restored records, so dn_rehearsal.sql can prove what the migration, its passes, the rollback and the re-apply move and what they do not. Never on live.
create schema zz_dn_rehearsal;
create function zz_dn_rehearsal.lines() returns setof text language sql stable set timezone to 'Asia/Manila' as $l$
select l from (
select l from (select 'N ' || g::date || ' ' || coalesce(
         (select (x ->> 'nightly_rate')::numeric from jsonb_array_elements(c.card -> 'promotions') x where g::date between (x ->> 'first_night')::date and (x ->> 'last_night')::date order by x ->> 'first_night' limit 1),
         (c.card -> 'auto' ->> to_char(g, 'YYYY-MM-DD'))::numeric,
         (select (u ->> 'base')::numeric from jsonb_array_elements(c.card -> 'upcoming') u where (u ->> 'effective_from')::date <= g::date order by u ->> 'effective_from' desc limit 1),
         (c.card ->> 'base')::numeric)::text || ' added ' || coalesce(public._folio_night_price_v1(c.id, g::date) ->> 'price', '-') || ' ' || coalesce(public._folio_night_price_v1(c.id, g::date) ->> 'source', '-')
  from (select '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'::uuid id, (now() at time zone 'Asia/Manila')::date today, public.get_rate_card_v1('6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'::uuid) card) c, generate_series(c.today::timestamp, (c.today + 399)::timestamp, interval '1 day') g) q(l)
union all
select l from (select 'C ' || (public.get_rate_card_v1() - array['auto', 'offers', 'fees'])::text) q(l)
union all
select l from (select 'F deposit ' || (x ->> 'deposit_required') || ' early ' || (x ->> 'early_fee_per_hour') || ' late ' || (x ->> 'late_fee_per_hour') from (select public._booking_policy_v1() x) q) q(l)
union all
select l from (select 'B ' || left(md5(b.id::text), 10) || ' ' || b.checkin_date || ' ' || b.checkout_date || ' ' || b.status || ' total ' || coalesce(b.total_amount::text, '-') || ' down ' || coalesce(b.deposit_amount::text, '-')
       || ' deposit ' || coalesce(b.security_deposit_required::text, '-') || ' v' || coalesce(b.folio_version::text, '-')
       || ' lines ' || (select count(*) || '/' || coalesce(sum(a.amount_delta), 0) from public.booking_adjustments a where a.booking_id = b.id)
       || ' paid ' || (select count(*) || '/' || coalesce(sum(y.amount), 0) from public.booking_payments y where y.booking_id = b.id and y.voided_at is null)
       || ' money ' || md5(coalesce(public._folio_money_v1(b.id)::text, ''))
  from public.booking_inquiries b) q(l)
union all
select l from (select 'T ' || to_char(t.transaction_date, 'YYYY-MM') || ' ' || t.txn_type || ' ' || count(*) || ' ' || sum(t.gross_amount) from public.transactions t group by to_char(t.transaction_date, 'YYYY-MM'), t.txn_type) q(l)
union all
select l from (select 'E ' || left(md5(e.uid), 10) || ' ' || e.checkin_date || ' ' || e.checkout_date || ' ' || e.status || ' in ' || coalesce(e.checkin_time::text, '-') || ' out ' || coalesce(e.checkout_time::text, '-')
       || ' row ' || md5((to_jsonb(e) - 'synced_at' - 'updated_at')::text) from public.calendar_events e) q(l)
union all
select l from (select 'P request ' || left(md5(r.id::text), 10) || ' ' || r.status || ' ' || coalesce(r.total_amount::text, '-') || ' row ' || md5((to_jsonb(r) - 'updated_at')::text) from public.staff_pay_requests r) q(l)
union all
select l from (select 'P rates ' || count(*) || ' ' || md5(coalesce(string_agg(to_jsonb(x)::text, ',' order by x.id::text), '')) from public.staff_role_pay_rates x) q(l)
union all
select l from (select 'P clean ' || left(md5(s.id::text), 10) || ' ' || coalesce(s.cleaning_type, '-') || ' fee ' || coalesce(s.fee_amount::text, '-') || ' paid ' || (s.fee_paid_at is not null)::text || ' row ' || md5(to_jsonb(s)::text) from public.cleaning_sessions s) q(l)
union all
select l from (select 'K marks ' || count(*) || ' ' || md5(coalesce(string_agg(to_jsonb(m)::text, ',' order by to_jsonb(m)::text), '')) from public.staff_stay_marks m) q(l)
union all
select l from (select 'D settings ' || md5(coalesce(string_agg(to_jsonb(x)::text, ',' order by x.id::text), '')) from public.entry_settings x) q(l)
union all
select l from (select 'D points ' || md5(coalesce(string_agg(to_jsonb(x)::text, ',' order by x.entry_key::text), '')) from public.entry_points x) q(l)
union all
select l from (select 'D grants ' || count(*) || ' ' || md5(coalesce(string_agg(to_jsonb(x)::text, ',' order by x.id::text), '')) from public.entry_grants x) q(l)
union all
select l from (select 'D keys ' || md5(coalesce(string_agg(to_jsonb(x)::text, ',' order by x.role::text), '')) from public.entry_default_keys x) q(l)
union all
select l from (select 'D functions ' || count(*) || ' ' || md5(coalesce(string_agg(p.oid::regprocedure::text || md5(replace(pg_get_functiondef(p.oid), chr(13), '')) || coalesce(p.proacl::text, '-'), ',' order by p.oid::regprocedure::text), '')) from pg_proc p where p.pronamespace = 'public'::regnamespace and p.prokind = 'f' and p.proname like 'entry\_%') q(l)
) s
$l$;
create function zz_dn_rehearsal.fp() returns text language sql stable as $f$ select md5(concat_ws('|',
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
)) $f$;
-- The backup is taken with --no-acl, so the restored copy has NO grants. The rollback (undo-dn-db.sql, word for word) recreates exactly one function that
-- exists before the release, door_codes_tick_v1, and restates its live grant (service_role only). Without this the 'before' fingerprint would differ from
-- the one after the rollback by that ACL only. Normalise exactly this one, with the rollback's own statements, only where the restored copy has no ACL;
-- nothing else is touched (the three helpers it drops are new).
do $acl$
begin
  if to_regprocedure('public.door_codes_tick_v1(timestamptz)') is null or to_regprocedure('public.door_codes_report_v4(jsonb)') is null then
    raise exception 'rehearsal pre: the restored copy does not hold door_lock_codes_20270206 (door_codes_tick_v1 or door_codes_report_v4 missing)' using errcode = '55000';
  end if;
  if (select proacl is null from pg_proc where oid = 'public.door_codes_tick_v1(timestamptz)'::regprocedure) then
    revoke all on function public.door_codes_tick_v1(timestamptz) from public, anon, authenticated, service_role;
    grant execute on function public.door_codes_tick_v1(timestamptz) to service_role;
  end if;
end $acl$;
-- every door code row's own fields, as columns (id, stay, state, kind, setter, TTLock id, window, removed, hand hold, sent, digits kept); never printed
create function zz_dn_rehearsal.codes() returns table (id uuid, stay_uid text, lock_status text, kind text, set_by text, pwd text, vfrom timestamptz, vto timestamptz,
                                                     removed text, held boolean, sent boolean, has_code boolean)
language sql stable as $c$
  select d.id, d.stay_uid, d.lock_status, d.kind, coalesce(d.set_by::text, 'pass'), coalesce(d.ttlock_pwd_id::text, 'none'), d.valid_from, d.valid_to,
         coalesce(d.removed_reason, '-'), d.window_hand_key is not null, d.sent_at is not null, d.code is not null
    from public.door_codes d
$c$;
create table zz_dn_rehearsal.before_codes as select * from zz_dn_rehearsal.codes();
-- a row of before is "as before" when its own fields are the same, or the lock read only filled its state (pending or failed -> on the lock, same TTLock id)
-- or linked it (no TTLock id -> one, on the lock); the count of rows that are not is what the suite asserts to be 0
create function zz_dn_rehearsal.moved() returns bigint language sql stable as $m$
  select count(*) from zz_dn_rehearsal.before_codes b left join zz_dn_rehearsal.codes() c on c.id = b.id
   where c.id is null
      or (c.stay_uid, c.kind, c.set_by, c.vfrom, c.vto, c.removed, c.held, c.sent, c.has_code) is distinct from (b.stay_uid, b.kind, b.set_by, b.vfrom, b.vto, b.removed, b.held, b.sent, b.has_code)
      or not (c.pwd = b.pwd and c.lock_status = b.lock_status
              or c.pwd = b.pwd and b.pwd <> 'none' and b.lock_status in ('pending', 'failed') and c.lock_status = 'on_lock'
              or b.pwd = 'none' and c.pwd <> 'none' and b.lock_status in ('pending', 'failed') and c.lock_status = 'on_lock' and b.removed = '-')
$m$;
create table zz_dn_rehearsal.before_lines as select zz_dn_rehearsal.lines() l;
create table zz_dn_rehearsal.before_fp as select zz_dn_rehearsal.fp() fp;
-- the alert reason check as it is before (not in the fingerprint: constraints are not), and the stays the migration will mark as already told
create table zz_dn_rehearsal.before_check as select pg_get_constraintdef(c.oid) def from pg_constraint c
 where c.conname = 'door_code_nudges_reason_check' and c.conrelid = 'public.door_code_nudges'::regclass;
create table zz_dn_rehearsal.before_due as
  select d.property_id, d.stay_uid, max(ev.id) last_ev from public.door_code_events ev join public.door_codes d on d.id = ev.door_code_id
   where ev.at > now() - interval '1 day' and ev.at <= now()
     and coalesce(case when ev.kind in ('linked', 'taken_from_lock', 'on_lock') then true
                       when ev.kind in ('set', 'changed') then ev.by_user is not null and (ev.detail ->> 'reason') is distinct from 'clash'
                       when ev.kind = 'removed' then coalesce(ev.detail ->> 'reason', '') not in ('changed', 'clash') and (ev.by_user is not null or ev.detail ->> 'reason' = 'cancelled')
                       else false end, false)
   group by d.property_id, d.stay_uid;
create table zz_dn_rehearsal.before_nudges as select reason, ref, claimed_at, sent_at from public.door_code_nudges;
