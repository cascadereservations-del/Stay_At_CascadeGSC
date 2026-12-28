-- door_code_three_tries_20270222 (owner, 28 Dec 2026: "limit this to 3 tries then notify admin to check and possibly manually delete, though have also mechanism
-- that troubleshoots any error automatically if possible"). Only for taking an ended code OFF the lock. A code that must go ON the lock is still tried until it is there
-- (the guest needs it).
--  Try 1 and 2: delete. After each failed try the lock's list is read again: an entry that is gone counts as done. Try 3: the entry gets an end date of now, so the
--  code stops also when the lock refuses the delete. After 3 failed tries nothing more is sent, and owner/admin get lock_code_still_open ("Delete it in TTLock"), then
--  daily while it still opens. When the lock was away and is back (alert lock_back SENT: an unsent one is claimed again each hour), the 3 tries start again once.
alter table public.door_codes add column if not exists lock_fails smallint not null default 0;
comment on column public.door_codes.lock_fails is 'door_code_three_tries_20270222: failed tries to take this ended code off the lock. At 3 the app stops and tells owner/admin.';

-- Try 3 is "end it now" instead of "delete it". Not while an active code with the same digits waits for the lock: the job would take over this very entry for that guest.
create or replace function public.door_lock_end_now_v1(p_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.door_codes d where d.id = p_id and d.removed_at is not null and d.lock_fails = 2
                    and not exists (select 1 from public.door_codes n where n.property_id = d.property_id and n.removed_at is null and n.ttlock_pwd_id is null and n.code = d.code));
$$;
-- The app is still taking this entry off by itself (up to 2 hours after the check-out): no "Delete it in TTLock" yet.
create or replace function public.door_lock_tries_v1(p_property_id uuid, p_pwd_id bigint, p_checkout_at timestamptz, p_now timestamptz)
returns boolean language sql stable security definer set search_path = '' as $$
  select (select s.lock_writes from public.door_codes_settings_v1() s) and p_now < p_checkout_at + interval '2 hours'
         and not public.door_lock_protected_v1(p_property_id, p_pwd_id)
         and not exists (select 1 from public.door_codes d where d.property_id = p_property_id and d.ttlock_pwd_id = p_pwd_id and d.removed_at is not null and d.lock_fails >= 3)
         and exists (select 1 from public.door_codes d where d.property_id = p_property_id and d.ttlock_pwd_id = p_pwd_id and d.lock_status <> 'removed');
$$;
revoke all on function public.door_lock_end_now_v1(uuid), public.door_lock_tries_v1(uuid, bigint, timestamptz, timestamptz) from public, anon, authenticated, service_role;

do $p$
declare
  r record; v_def text; i int;
begin
  for r in select * from (values
    ('public.door_codes_tick_v1(timestamptz)', 'd.lock_fails < 3',
     array['select coalesce(jsonb_agg(j.x order by j.o, j.at), ''[]''::jsonb) into v_jobs from (',
           '''op'', case when d.removed_at is not null then ''delete''',
           '''start_ms'', (extract(epoch from d.valid_from) * 1000)::bigint, ''end_ms'', (extract(epoch from d.valid_to) * 1000)::bigint,',
           '(d.removed_at is not null and d.ttlock_pwd_id is not null and not exists (select 1 from public.door_codes k'],
     array['update public.door_codes d set lock_fails = 0 where d.removed_at is not null and d.lock_status = ''failed'' and d.lock_fails >= 3
       and exists (select 1 from public.door_code_nudges b where b.property_id = d.property_id and b.reason = ''lock_back'' and b.sent_at > d.lock_tried_at);
    select coalesce(jsonb_agg(j.x order by j.o, j.at), ''[]''::jsonb) into v_jobs from (',
           '''op'', case when public.door_lock_end_now_v1(d.id) then ''change'' when d.removed_at is not null then ''delete''',
           '''start_ms'', (extract(epoch from case when d.removed_at is null then d.valid_from else least(d.valid_from, p_now - interval ''1 hour'') end) * 1000)::bigint, ''end_ms'', (extract(epoch from case when d.removed_at is null then d.valid_to else p_now + interval ''1 minute'' end) * 1000)::bigint,',
           '(d.removed_at is not null and d.lock_fails < 3 and d.ttlock_pwd_id is not null and not exists (select 1 from public.door_codes k']),
    ('public.door_codes_report_v1(jsonb)', 'c.lock_fails +',
     array['if not v_ok and x ->> ''op'' = ''delete'' and d.removed_at is not null',
           'elsif v_ok and x ->> ''op'' = ''delete'' then',
           'coalesce(nullif(v_err, ''''), ''TTLock did not answer''), lock_tried_at = v_now where c.id = d.id;',
           'end if;
        insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at) values (''lock_failed'', d.id::text, d.property_id, d.stay_uid, v_now)'],
     array['if not v_ok and x ->> ''op'' in (''delete'', ''change'') and d.removed_at is not null',
           'elsif v_ok and x ->> ''op'' = ''change'' and d.removed_at is not null and d.lock_fails = 2 then
      -- the third try: the entry has an end date of now, so it opens no more
      update public.door_codes c set lock_status = ''removed'', code = null, lock_error = null, lock_tried_at = v_now where c.id = d.id;
      update public.door_lock_codes c set end_at = v_now + interval ''1 minute'' where c.property_id = d.property_id and c.pwd_id = d.ttlock_pwd_id;
    elsif v_ok and x ->> ''op'' = ''delete'' then',
           'coalesce(nullif(v_err, ''''), ''TTLock did not answer''), lock_tried_at = v_now,
               lock_fails = c.lock_fails + case when d.removed_at is not null then 1 else 0 end where c.id = d.id;',
           'end if;
        if d.removed_at is not null and d.lock_fails = 2 then
          v_one := public.door_lock_claim_v1(''lock_code_still_open'', ''still_open:'' || d.ttlock_pwd_id || '':'' || to_char((v_now at time zone ''Asia/Manila'')::date, ''YYYYMMDD''), d.property_id, d.stay_uid, v_now);
          v_nudges := v_nudges || coalesce(v_one, ''[]''::jsonb); v_one := null;
        end if;
        insert into public.door_code_nudges (reason, ref, property_id, stay_uid, claimed_at) select ''lock_failed'', d.id::text, d.property_id, d.stay_uid, v_now where d.removed_at is null']),
    ('public.door_lock_list_due_v1(uuid,timestamptz)', 'f.lock_fails',
     array['or s.list_tried_at <= p_now - interval ''55 minutes'''],
     array['or s.list_tried_at <= p_now - interval ''55 minutes''
      or exists (select 1 from public.door_codes f where f.property_id = p_property_id and f.removed_at is not null and f.lock_status = ''failed'' and f.lock_fails > 0
                   and f.lock_tried_at >= s.list_tried_at)']),
    ('public.door_lock_needs_v1(uuid,timestamptz)', 'door_lock_tries_v1',
     array['where g.checkout_at is not null and p_now >= g.checkout_at'],
     array['where g.checkout_at is not null and p_now >= g.checkout_at and not public.door_lock_tries_v1(g.property_id, g.pwd_id, g.checkout_at, p_now)'])
    ) v(fn, mark, olds, news)
  loop
    v_def := replace(pg_get_functiondef(r.fn::regprocedure), chr(13), '');
    continue when position(r.mark in v_def) > 0; -- a second run
    for i in 1 .. array_length(r.olds, 1) loop
      if (length(v_def) - length(replace(v_def, replace(r.olds[i], chr(13), ''), ''))) / length(replace(r.olds[i], chr(13), '')) <> 1 then
        raise exception '% is not the expected body (part %)', r.fn, i using errcode = '55000';
      end if;
      v_def := replace(v_def, replace(r.olds[i], chr(13), ''), replace(r.news[i], chr(13), ''));
    end loop;
    execute v_def;
  end loop;
end $p$;
