-- One cleaning fee per stay (Lloyd, 22 Dec 2026: "one pay per stay ... mid stay clean are of separate pay, other miscellaneous approved expenses also are other pay").
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
--
-- Before: every cleaning report earned a fee, so a second report for the same stay earned a second one.
-- After: a new check-out (turnover) report for a stay that already has one is saved with fee_amount 0. An explicit 0 already means "no fee"
--   (get_admin_overview_v1, health_checks_core_v1). The pay lists leave it out and neither create function takes it.
-- The same stay = the same property and check-out date. The first report keeps the fee, whoever sent it.
-- Not touched: every report already in the table (only new ones are looked at), fees paid or requested, mid-stay, deep-clean and emergency reports,
--   cleans of a blocked period, supplies runs, expense claims. A report with no check-out date can't be matched, so it earns as today.
-- A look-up that fails never stops a report from being saved: it is a warning, and the report earns as today.
-- Rollback: supabase/rollbacks/20270129_one_fee_per_stay.sql

create or replace function public.cleaning_sessions_one_fee_trg() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.checkout_date is null or new.fee_paid_at is not null or coalesce(new.cleaning_type, 'turnover') not in ('turnover', 'checkout') then return new; end if;
  begin
    -- the per-date lock cleaning_sessions_link_advance_trg and the pay functions take, so two reports sent in the same instant see each other
    perform pg_advisory_xact_lock(hashtextextended('staff_pay_advance:' || new.checkout_date::text, 0));
    if exists (select 1 from public.cleaning_sessions x
                where x.property_id = new.property_id and x.checkout_date = new.checkout_date and x.id is distinct from new.id
                  and coalesce(x.cleaning_type, 'turnover') in ('turnover', 'checkout'))
       -- a blocked period (maintenance) is not a stay: the app lets it be cleaned on several days, each its own clean
       and (exists (select 1 from public.calendar_events e where e.property_id = new.property_id and e.checkout_date = new.checkout_date and e.status not in ('blocked', 'cancelled'))
            or not exists (select 1 from public.calendar_events e where e.property_id = new.property_id and e.checkout_date = new.checkout_date and e.status = 'blocked')) then
      new.fee_amount := 0;
    end if;
  exception when others then
    raise warning 'cleaning_sessions_one_fee_trg: could not check the stay of % (%)', new.id, sqlstate;
  end;
  return new;
end $$;
revoke all on function public.cleaning_sessions_one_fee_trg() from public, anon, authenticated, service_role;
comment on function public.cleaning_sessions_one_fee_trg() is 'One cleaning fee per stay: a second check-out report for the same check-out date is saved with fee_amount 0 (no fee).';

drop trigger if exists cleaning_sessions_one_fee on public.cleaning_sessions;
create trigger cleaning_sessions_one_fee before insert on public.cleaning_sessions for each row execute function public.cleaning_sessions_one_fee_trg();

do $patch$
declare
  r record; v_def text; v_md5 text;
begin
  for r in select * from (values
    ('public.staff_pay_candidates_v1()', 'd128fe18aa28ba1a411eb2cfe91c9724', '935b74f720334b8f7879cec41eabbaf7',
     $a$and cs.fee_paid_at is null and cs.pay_request_id is null$a$,
     $b$and cs.fee_paid_at is null and cs.pay_request_id is null and cs.fee_amount is distinct from 0$b$),
    ('public.staff_pay_admin_list_v1()', 'e95f0323cd81df86f6ae324e84d42682', 'ae47d0544e8a342ee7cbda9e298d530a',
     $a$and cs.fee_paid_at is null and cs.pay_request_id is null$a$,
     $b$and cs.fee_paid_at is null and cs.pay_request_id is null and cs.fee_amount is distinct from 0$b$),
    ('public.staff_pay_request_create_v2(jsonb,uuid[],jsonb,jsonb,text)', 'd6395703742f48d512c76b8894c33366', '0dd31b0bf7cb465bf05142cce917f28f',
     $a$if v_s.fee_paid_at is not null or v_s.pay_request_id is not null then$a$,
     $b$if v_s.fee_paid_at is not null or v_s.pay_request_id is not null or v_s.fee_amount = 0 then$b$),
    ('public.staff_pay_admin_create_v2(uuid,jsonb,uuid[],jsonb,text)', '54eddd292a0a6170d53582fc7b8f5c58', 'd5abaa5dcd4eed8a852c93f5e5988dd6',
     $a$if v_s.fee_paid_at is not null or v_s.pay_request_id is not null then$a$,
     $b$if v_s.fee_paid_at is not null or v_s.pay_request_id is not null or v_s.fee_amount = 0 then$b$)
  ) as t(fn, md5_from, md5_to, anchor, body) loop
    select md5(replace(p.prosrc, chr(13), '')), replace(pg_get_functiondef(p.oid), chr(13), '') into v_md5, v_def from pg_proc p where p.oid = to_regprocedure(r.fn);
    continue when v_md5 = r.md5_to; -- already done
    if v_md5 is distinct from r.md5_from then
      raise exception 'one fee: % is not a known body (md5 %): re-cut it from the live body', r.fn, coalesce(v_md5, 'missing') using errcode = '55000';
    end if;
    if (length(v_def) - length(replace(v_def, r.anchor, ''))) <> length(r.anchor) then
      raise exception 'one fee: the anchor is not in % exactly once', r.fn using errcode = '55000';
    end if;
    execute replace(v_def, r.anchor, r.body);
    select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.oid = to_regprocedure(r.fn);
    if v_md5 is distinct from r.md5_to then
      raise exception 'one fee: % did not come out as reviewed (md5 %)', r.fn, v_md5 using errcode = '55000';
    end if;
  end loop;
end $patch$;
