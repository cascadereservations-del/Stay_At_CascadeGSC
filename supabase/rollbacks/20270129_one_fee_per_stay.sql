-- Rollback of 20270129000200_one_fee_per_stay.sql: the four pay functions as they were, and no trigger.
-- Reports saved with fee_amount 0 while the rule was on keep the 0. After this file the pay lists show them again, priced by the rate as before.
drop trigger if exists cleaning_sessions_one_fee on public.cleaning_sessions;
drop function if exists public.cleaning_sessions_one_fee_trg();

do $patch$
declare
  r record; v_def text; v_md5 text;
begin
  for r in select * from (values
    ('public.staff_pay_candidates_v1()', '935b74f720334b8f7879cec41eabbaf7', 'd128fe18aa28ba1a411eb2cfe91c9724',
     $a$and cs.fee_paid_at is null and cs.pay_request_id is null and cs.fee_amount is distinct from 0$a$,
     $b$and cs.fee_paid_at is null and cs.pay_request_id is null$b$),
    ('public.staff_pay_admin_list_v1()', 'ae47d0544e8a342ee7cbda9e298d530a', 'e95f0323cd81df86f6ae324e84d42682',
     $a$and cs.fee_paid_at is null and cs.pay_request_id is null and cs.fee_amount is distinct from 0$a$,
     $b$and cs.fee_paid_at is null and cs.pay_request_id is null$b$),
    ('public.staff_pay_request_create_v2(jsonb,uuid[],jsonb,jsonb,text)', '0dd31b0bf7cb465bf05142cce917f28f', 'd6395703742f48d512c76b8894c33366',
     $a$if v_s.fee_paid_at is not null or v_s.pay_request_id is not null or v_s.fee_amount = 0 then$a$,
     $b$if v_s.fee_paid_at is not null or v_s.pay_request_id is not null then$b$),
    ('public.staff_pay_admin_create_v2(uuid,jsonb,uuid[],jsonb,text)', 'd5abaa5dcd4eed8a852c93f5e5988dd6', '54eddd292a0a6170d53582fc7b8f5c58',
     $a$if v_s.fee_paid_at is not null or v_s.pay_request_id is not null or v_s.fee_amount = 0 then$a$,
     $b$if v_s.fee_paid_at is not null or v_s.pay_request_id is not null then$b$)
  ) as t(fn, md5_from, md5_to, anchor, body) loop
    select md5(replace(p.prosrc, chr(13), '')), replace(pg_get_functiondef(p.oid), chr(13), '') into v_md5, v_def from pg_proc p where p.oid = to_regprocedure(r.fn);
    continue when v_md5 = r.md5_to; -- already done
    if v_md5 is distinct from r.md5_from then
      raise exception 'one fee rollback: % is not a known body (md5 %): re-cut it from the live body', r.fn, coalesce(v_md5, 'missing') using errcode = '55000';
    end if;
    if (length(v_def) - length(replace(v_def, r.anchor, ''))) <> length(r.anchor) then
      raise exception 'one fee rollback: the anchor is not in % exactly once', r.fn using errcode = '55000';
    end if;
    execute replace(v_def, r.anchor, r.body);
    select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.oid = to_regprocedure(r.fn);
    if v_md5 is distinct from r.md5_to then
      raise exception 'one fee rollback: % did not come out as reviewed (md5 %)', r.fn, v_md5 using errcode = '55000';
    end if;
  end loop;
end $patch$;
