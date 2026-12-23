-- missing_report_nudge_rehearsal: pgTAP, run by Release-3.10.1.ps1 on the REHEARSAL COPY only (migration-rehearsal-on-host.sh, after the migration),
-- never on production. #149 ships no pgTAP suite; this one proves the two reads run on a copy of real production and that the app read refuses
-- a caller with no sign-in. Reads only, inside begin/rollback. The dates and counts themselves are printed from production after APPLY (read-only).
begin;
select plan(6);
select lives_ok($$select checkout_date from public.s_missing_reports_v1(now())$$, 's_missing_reports_v1(now()) reads on the copy');
select lives_ok($$select count(*) from public.staff_missing_report_nudges_due_v1(now())$$, 'staff_missing_report_nudges_due_v1(now()) reads on the copy');
select ok(coalesce((select bool_and(m.checkout_date between (now() at time zone 'Asia/Manila')::date - 7 and (now() at time zone 'Asia/Manila')::date and m.days_late between 0 and 7)
                      from public.s_missing_reports_v1(now()) m), true), 'every listed check-out is 0 to 7 Manila days old');
select ok(coalesce((select bool_and(d.stage in (1, 2) and d.user_id is not null) from public.staff_missing_report_nudges_due_v1(now()) d), true), 'every due push is stage 1 or 2 for one cleaner');
select is((select count(*)::integer from public.staff_missing_report_nudges), 0, 'the push ledger starts empty');
select is(public.staff_reports_missing_v1() ->> 'ok', 'false', 'with no signed-in user the app read refuses');
select * from finish();
rollback;
