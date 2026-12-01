-- D-451: the staff reminder for a free mid-stay clean. public.midstay_clean_task_v1 files ONE follow_up_tasks row per active cleaner of the property
-- (single assignee column), idempotent per ref and cleaner; the cleaners see their row through tasks_list_v1; the hourly system_tasks_sweep_v1 closes it
-- after its due date (Manila) or once a mid_stay cleaning_session is filed on or after that day.
--
-- Synthetic data only (e95... uuids), all inside begin/rollback; roles are impersonated with request.jwt.claims as d301_pay_rates_tasks.sql does.
-- The rehearsal database is a restored backup that may hold real tasks the sweep can close, so the first sweep's count is asserted ">= the synthetic ones"
-- and the second sweep must return zeros.
--
-- Properties: P1 two active cleaners (C1, C2), a disabled cleaner (C3), an admin (A1); P2 no cleaner at all; P3 holds only C4; P4 and P5 hold C1.
-- Hand-computed (D = manila_today()):
--   call A  P1 'mt-a'      due D      -> 2 rows (C1, C2)             sweep 1: stays open (due today, no mid_stay clean yet); sweep 3: closes (clean filed)
--   call B  P2 'mt-b'      due D      -> 1 unassigned row            (no cleaner: the admin still sees it)
--   call C  P1 'mt-past'   due D - 1  -> 2 rows                      sweep 1: closed 'the clean day has passed'
--   call F  P1 'mt-future' due D + 2  -> 2 rows                      sweep 1 and 3: open (a clean filed today is before its due day)
--   call G  P4 'mt-filed'  due D      -> 1 row (C1), a mid_stay session of P4 today  -> sweep 1: closed 'the mid-stay clean has been filed'
--   call H  P5 'mt-turn'   due D      -> 1 row (C1), only a turnover session of P5   -> sweep 1: stays open
--   sweep 1 closes 2 (past) + 1 (filed) = 3 rows, counted under "info"; sweep 3 closes mt-a's 2 rows.
begin;
select plan(36);

create temp table _t(k text primary key, v jsonb);
grant all on _t to public;
create function pg_temp.as_user(u uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated', 'aal', 'aal1', 'iat', extract(epoch from now())::bigint)::text, true),
         set_config('role', 'authenticated', true)
$$;
grant execute on function pg_temp.as_user(uuid) to public;

-- structure ------------------------------------------------------------------------------------------------------------------------------------------
select has_function('public', 'midstay_clean_task_v1', array['uuid', 'text', 'text', 'text', 'date'], 'midstay_clean_task_v1 exists');
select is_definer('public', 'midstay_clean_task_v1', array['uuid', 'text', 'text', 'text', 'date'], 'it is security definer');
select ok((select proconfig = array['search_path=""'] from pg_proc where oid = 'public.midstay_clean_task_v1(uuid,text,text,text,date)'::regprocedure), 'it has an empty search_path');
select ok(has_function_privilege('service_role', 'public.midstay_clean_task_v1(uuid,text,text,text,date)', 'execute')
      and not has_function_privilege('anon', 'public.midstay_clean_task_v1(uuid,text,text,text,date)', 'execute')
      and not has_function_privilege('authenticated', 'public.midstay_clean_task_v1(uuid,text,text,text,date)', 'execute'), 'service_role only: no execute for anon or authenticated');
select ok(not exists (select 1 from pg_proc p, aclexplode(p.proacl) a where p.oid = 'public.midstay_clean_task_v1(uuid,text,text,text,date)'::regprocedure and a.grantee = 0), 'PUBLIC has no execute grant');
select ok(position('mid_stay' in (select prosrc from pg_proc where oid = 'public.due_guest_messages_v1(timestamptz)'::regprocedure)) = 0, 'due_guest_messages_v1 no longer has a mid_stay branch');

-- fixtures -------------------------------------------------------------------------------------------------------------------------------------------
insert into public.properties(id, name, is_active) values
 ('e9510000-0000-4000-8000-000000000001', 'D451 P1 two cleaners', true),
 ('e9510000-0000-4000-8000-000000000002', 'D451 P2 no cleaner', true),
 ('e9510000-0000-4000-8000-000000000003', 'D451 P3 other', true),
 ('e9510000-0000-4000-8000-000000000004', 'D451 P4 filed', true),
 ('e9510000-0000-4000-8000-000000000005', 'D451 P5 turnover only', true) on conflict (id) do nothing;
insert into auth.users(id) values ('e9520000-0000-4000-8000-0000000000a1'), ('e9520000-0000-4000-8000-0000000000a2'), ('e9520000-0000-4000-8000-0000000000a3'),
  ('e9520000-0000-4000-8000-0000000000a4'), ('e9520000-0000-4000-8000-0000000000a5');
-- a1 C1 cleaner, a2 C2 cleaner, a3 C3 disabled cleaner, a4 A1 admin, a5 C4 cleaner of P3 only
insert into public.staff_access_profiles(user_id, role, disabled_at) values
  ('e9520000-0000-4000-8000-0000000000a1', 'cleaner', null), ('e9520000-0000-4000-8000-0000000000a2', 'cleaner', null),
  ('e9520000-0000-4000-8000-0000000000a3', 'cleaner', now()), ('e9520000-0000-4000-8000-0000000000a4', 'admin', null),
  ('e9520000-0000-4000-8000-0000000000a5', 'cleaner', null);
insert into public.staff_property_access(user_id, property_id) values
  ('e9520000-0000-4000-8000-0000000000a1', 'e9510000-0000-4000-8000-000000000001'), ('e9520000-0000-4000-8000-0000000000a1', 'e9510000-0000-4000-8000-000000000004'),
  ('e9520000-0000-4000-8000-0000000000a1', 'e9510000-0000-4000-8000-000000000005'),
  ('e9520000-0000-4000-8000-0000000000a2', 'e9510000-0000-4000-8000-000000000001'), ('e9520000-0000-4000-8000-0000000000a3', 'e9510000-0000-4000-8000-000000000001'),
  ('e9520000-0000-4000-8000-0000000000a4', 'e9510000-0000-4000-8000-000000000001'), ('e9520000-0000-4000-8000-0000000000a5', 'e9510000-0000-4000-8000-000000000003');

-- the RPC --------------------------------------------------------------------------------------------------------------------------------------------
select is(public.midstay_clean_task_v1('e9510000-0000-4000-8000-000000000001', 'mt-a', 'Mid-stay clean today: Dina (only if the guest said yes - check with Marifel)',
            'Clean 1 of 2 for Dina. Ask Marifel before going in.', public.manila_today()),
  '{"ok":true,"cleaners":2,"created":2}'::jsonb, 'call A: two active cleaners, two rows created');
select is((select count(*)::int from public.follow_up_tasks where source_kind = 'midstay_clean' and source_ref = 'mt-a'), 2, 'call A: exactly two rows');
select is((select array_agg(assignee_user_id order by assignee_user_id) from public.follow_up_tasks where source_kind = 'midstay_clean' and source_ref = 'mt-a'),
  array['e9520000-0000-4000-8000-0000000000a1'::uuid, 'e9520000-0000-4000-8000-0000000000a2'::uuid],
  'assigned to C1 and C2 only: not the disabled cleaner, the admin or another property''s cleaner');
select ok((select bool_and(status = 'open' and priority = 'normal' and purpose = 'other' and guest_id is null and booking_id is null
                           and idempotency_key = 'system:midstay_clean:mt-a:' || assignee_user_id::text
                           and (due_at at time zone 'Asia/Manila') = (public.manila_today() + time '08:00'))
            from public.follow_up_tasks where source_kind = 'midstay_clean' and source_ref = 'mt-a'),
  'rows are open, normal, carry no guest or booking id, are keyed per cleaner and due 08:00 Manila on the clean day');
select is(public.midstay_clean_task_v1('e9510000-0000-4000-8000-000000000001', 'mt-a', 'Mid-stay clean today: Dina (only if the guest said yes - check with Marifel)',
            'Clean 1 of 2 for Dina. Ask Marifel before going in.', public.manila_today()),
  '{"ok":true,"cleaners":2,"created":0}'::jsonb, 'a rerun is idempotent: nothing created');
select is((select count(*)::int from public.follow_up_tasks where source_kind = 'midstay_clean' and source_ref = 'mt-a'), 2, 'a rerun leaves two rows');
select is(public.midstay_clean_task_v1('e9510000-0000-4000-8000-000000000002', 'mt-b', 'Mid-stay clean today: Noel (only if the guest said yes - check with Marifel)', null, public.manila_today()),
  '{"ok":true,"cleaners":0,"created":1}'::jsonb, 'call B: no cleaner on the property -> one unassigned row');
select ok((select count(*) = 1 and bool_and(assignee_user_id is null and status = 'open' and idempotency_key = 'system:midstay_clean:mt-b:unassigned')
            from public.follow_up_tasks where source_kind = 'midstay_clean' and source_ref = 'mt-b'), 'the unassigned row is open and keyed :unassigned');
select is((public.midstay_clean_task_v1('e9510000-0000-4000-8000-000000000002', 'mt-b', 'Mid-stay clean today: Noel (only if the guest said yes - check with Marifel)', null, public.manila_today())) ->> 'created',
  '0', 'the unassigned row is idempotent too');
select throws_ok($$select public.midstay_clean_task_v1('e9510000-0000-4000-8000-000000000001', 'mt-x', 'ab', null, public.manila_today())$$,
  '22023', 'title must be 3-200 characters', 'a too-short title is refused');
select throws_ok($$select public.midstay_clean_task_v1('e9510000-0000-4000-8000-000000000001', 'mt-x', 'Mid-stay clean today', null, null)$$,
  '22023', 'due date is required', 'a missing due date is refused');
select throws_ok($$select public.midstay_clean_task_v1('e9510000-0000-4000-8000-000000000001', '', 'Mid-stay clean today', null, public.manila_today())$$,
  '22023', 'source ref is required (1-100 characters)', 'an empty ref is refused');
select is((select count(*)::int from public.follow_up_tasks where source_ref = 'mt-x'), 0, 'a refused call writes nothing');

-- the other tasks used by the sweep ------------------------------------------------------------------------------------------------------------------
select public.midstay_clean_task_v1('e9510000-0000-4000-8000-000000000001', 'mt-past', 'Mid-stay clean: past day', null, public.manila_today() - 1);
select public.midstay_clean_task_v1('e9510000-0000-4000-8000-000000000001', 'mt-future', 'Mid-stay clean: future day', null, public.manila_today() + 2);
select public.midstay_clean_task_v1('e9510000-0000-4000-8000-000000000004', 'mt-filed', 'Mid-stay clean: filed today', null, public.manila_today());
select public.midstay_clean_task_v1('e9510000-0000-4000-8000-000000000005', 'mt-turn', 'Mid-stay clean: turnover only', null, public.manila_today());
insert into public.cleaning_sessions(id, submission_id, cleaner_name, property_id, cleaning_type, submitted_by_user_id, nights_stayed, checkout_date, cleaned_at) values
 ('e9530000-0000-4000-8000-000000000004', 'd451-p4-mid', 'Synthetic Cleaner', 'e9510000-0000-4000-8000-000000000004', 'mid_stay', 'e9520000-0000-4000-8000-0000000000a1', 6, current_date + 3, now()),
 ('e9530000-0000-4000-8000-000000000005', 'd451-p5-turn', 'Synthetic Cleaner', 'e9510000-0000-4000-8000-000000000005', 'turnover', 'e9520000-0000-4000-8000-0000000000a1', 1, current_date, now());

-- what the staff see ---------------------------------------------------------------------------------------------------------------------------------
select pg_temp.as_user('e9520000-0000-4000-8000-0000000000a1');
insert into _t select 'c1', public.tasks_list_v1('e9510000-0000-4000-8000-000000000001');
select pg_temp.as_user('e9520000-0000-4000-8000-0000000000a2');
insert into _t select 'c2', public.tasks_list_v1('e9510000-0000-4000-8000-000000000001');
select pg_temp.as_user('e9520000-0000-4000-8000-0000000000a4');
insert into _t select 'a1', public.tasks_list_v1('e9510000-0000-4000-8000-000000000001');
select pg_temp.as_user('e9520000-0000-4000-8000-0000000000a5');
insert into _t select 'c4', public.tasks_list_v1('e9510000-0000-4000-8000-000000000001');
reset role;
select is((select count(*)::int from _t, jsonb_array_elements(v -> 'tasks') t where k = 'c1' and t ->> 'title' like 'Mid-stay clean today: Dina%'), 1, 'C1 sees her one mid-stay row in Tasks');
select ok((select (t ->> 'mine')::boolean and t ->> 'kind' = 'system' and t -> 'assignee_id' = 'null'::jsonb and t ->> 'status' = 'open'
            from _t, jsonb_array_elements(v -> 'tasks') t where k = 'c1' and t ->> 'title' like 'Mid-stay clean today: Dina%'), 'it is flagged mine, open and shows no assignee id');
select is((select count(*)::int from _t, jsonb_array_elements(v -> 'tasks') t where k = 'c2' and t ->> 'title' like 'Mid-stay clean today: Dina%'), 1, 'C2 sees her own row, not C1''s');
select is((select count(*)::int from _t, jsonb_array_elements(v -> 'tasks') t where k = 'a1' and t ->> 'title' like 'Mid-stay clean today: Dina%'), 2, 'the admin (manager view) sees both rows');
select is((select v ->> 'reason' from _t where k = 'c4'), 'not_authorized', 'a cleaner of another property sees nothing of P1');
-- text fields only: random ids and timestamps in the whole row can contain 0917 by chance
select ok((select not bool_or(concat_ws(' ', t ->> 'title', t ->> 'detail', t ->> 'assignee_label') ~ '(PHP|P)\s?[0-9]|[0-9]{3}\s?pesos|0917|@|pin|door code')
             from _t, jsonb_array_elements(v -> 'tasks') t where k in ('c1', 'c2') and t ->> 'title' like 'Mid-stay clean%'), 'no phone, e-mail, PIN or money-shaped value reaches a cleaner');

-- the sweep ------------------------------------------------------------------------------------------------------------------------------------------
create temp table d451_first as select public.system_tasks_sweep_v1() as r;
select ok((select (r ->> 'info')::int >= 3 from d451_first), 'sweep 1 closed at least the 3 synthetic midstay_clean rows (counted under info)');
select is((select count(*)::int from public.follow_up_tasks where source_ref = 'mt-past' and status = 'done' and completed_at is not null
            and completion_note = 'Closed automatically: the clean day has passed.'), 2, 'a clean day in the past: both rows closed with their note');
select is((select count(*)::int from public.follow_up_tasks where source_ref = 'mt-a' and status = 'open'), 2, 'due today and no mid_stay clean filed: stays open');
select is((select count(*)::int from public.follow_up_tasks where source_ref = 'mt-future' and status = 'open'), 2, 'due in 2 days: stays open');
select ok((select status = 'done' and completion_note = 'Closed automatically: the mid-stay clean has been filed.' from public.follow_up_tasks where source_ref = 'mt-filed'),
  'a mid_stay session of the property on the clean day closes it');
select is((select status from public.follow_up_tasks where source_ref = 'mt-turn'), 'open', 'a turnover session does not close it');
select is((select status from public.follow_up_tasks where source_ref = 'mt-b'), 'open', 'the unassigned row (due today) stays open');
select is(public.system_tasks_sweep_v1(), '{"guest_details":0,"missed_cleaning":0,"meter":0,"info":0}'::jsonb, 'second sweep closes nothing and keeps its four keys');

-- a mid_stay clean is filed on P1 today: the two rows of mt-a close, the future one does not ------------------------------------------------------------
insert into public.cleaning_sessions(id, submission_id, cleaner_name, property_id, cleaning_type, submitted_by_user_id, nights_stayed, checkout_date, cleaned_at) values
 ('e9530000-0000-4000-8000-000000000001', 'd451-p1-mid', 'Synthetic Cleaner', 'e9510000-0000-4000-8000-000000000001', 'mid_stay', 'e9520000-0000-4000-8000-0000000000a1', 6, current_date + 3, now());
select public.system_tasks_sweep_v1();
select is((select count(*)::int from public.follow_up_tasks where source_ref = 'mt-a' and status = 'done'
            and completion_note = 'Closed automatically: the mid-stay clean has been filed.'), 2, 'sweep 3: the filed clean closes both of mt-a''s rows');
select is((select count(*)::int from public.follow_up_tasks where source_ref = 'mt-future' and status = 'open'), 2, 'sweep 3: a clean filed today does not close a task due in 2 days');
select pg_temp.as_user('e9520000-0000-4000-8000-0000000000a1');
insert into _t select 'c1_after', public.tasks_list_v1('e9510000-0000-4000-8000-000000000001');
reset role;
select is((select string_agg(t ->> 'title', ' | ' order by t ->> 'title') from _t, jsonb_array_elements(v -> 'tasks') t where k = 'c1_after' and t ->> 'title' like 'Mid-stay clean%'),
  'Mid-stay clean: future day', 'afterwards C1 still sees only the future one: closed rows leave the open list');

select * from finish();
rollback;
