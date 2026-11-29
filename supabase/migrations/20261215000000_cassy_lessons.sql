-- 20261215000000_cassy_lessons.sql
-- Release cassy_lessons_20261215: the Cassy learning loop (contract: Cascade/docs/cassy-review-20261129/contract-lessons.md; owner answers of 2026-11-29). Additive.
-- (1) concierge_turn_stats.flags: flow flags of one reply (retry, reask, lang_flip, repeat, dates_unread), written by messenger-concierge.
-- (2) cassy_lessons: what the guest asked, what Cassy said and what the host typed, already masked by the caller. A lesson changes nothing Cassy says until an active
--     owner or admin taps Teach. RLS on, no anon or authenticated grant; the host text is never added to chat history. As a backstop to the caller's masking, capture
--     withholds a text that still trips the word-or-code check.
-- (3) app_settings cassy_learning {"capture": true}: the switch for capture. A missing row or any other value means off.
-- (4) cassy_lesson_capture_v1 (service_role): one lesson per thread per Manila day, at most 40 undecided rows.
-- (5) cassy_lessons_list, cassy_lesson_decide, cassy_learning_set (signed-in active owner or admin). Teach upserts one house_facts row and keeps the row it replaced in prev;
--     restore puts it back, newest teach of the topic first (restored_at marks the ones already undone). taught keeps what each teach wrote: restore and retire are
--     refused (changed_since) once the fact no longer matches it, so an edit made elsewhere is never lost. Business refusals return {ok:false, reason}; the wrong caller gets 42501.
-- (6) cassy_week_v1: every old key unchanged, plus flagged, flag_counts, takeovers, lessons_new.
-- (7) guest_retention_nightly_v1: also deletes lessons older than 180 days that were never taught, or whose teach was undone. Either purge failing records 'failed' and returns -1.
-- No begin/commit: the apply runner wraps the file with its ledger row. To undo apply supabase/rollbacks/20261215_cassy_lessons.sql.

do $guard$
declare v_got text;
begin
  select md5(replace(p.prosrc, chr(13), '')) into v_got from pg_proc p where p.oid = to_regprocedure('public.cassy_week_v1(timestamptz)');
  if v_got is distinct from '07bbf4f704d9eae6a8daeaa1ab807107' then
    raise exception 'cassy lessons: cassy_week_v1 is not the body this release was cut from (md5 %): already applied, or re-cut it from the live body', v_got using errcode = '55000';
  end if;
  select md5(replace(p.prosrc, chr(13), '')) into v_got from pg_proc p where p.oid = to_regprocedure('public.guest_retention_nightly_v1()');
  if v_got is distinct from '1e27418145110fa6b763178472ca3288' then
    raise exception 'cassy lessons: guest_retention_nightly_v1 is not the body this release was cut from (md5 %): re-cut it from the live body', v_got using errcode = '55000';
  end if;
end $guard$;

-- 1. flags ---------------------------------------------------------------------------------------------------------------------------------------
alter table public.concierge_turn_stats add column if not exists flags text[] not null default '{}';

-- 2. lessons ("if not exists": the rollback keeps the table when it holds taught lessons, and this file applies again over it) ----------------------
create table if not exists public.cassy_lessons (
  id          uuid primary key default gen_random_uuid(),
  created_at  timestamptz not null default now(),
  psid        text not null,
  source      text not null check (source in ('takeover', 'flag')),
  guest_text  text check (char_length(guest_text) <= 300),
  bot_text    text check (char_length(bot_text) <= 700),
  host_text   text check (char_length(host_text) <= 600),
  flags       text[] not null default '{}',
  status      text not null default 'new' check (status in ('new', 'taught', 'not_a_lesson', 'bug')),
  topic       text,
  prev        jsonb,
  taught      jsonb,  -- what the teach wrote (title, body, keywords, tier, is_active); a retire sets is_active false
  decided_by  text,
  decided_at  timestamptz,
  restored_at timestamptz
);
create index if not exists cassy_lessons_status_created_idx on public.cassy_lessons (status, created_at);
create index if not exists cassy_lessons_psid_created_idx on public.cassy_lessons (psid, created_at);
comment on table public.cassy_lessons is 'Cassy learning loop: masked guest, bot and host text of one takeover. Rows never taught, or whose teach was undone, are deleted after 180 days; at most 40 undecided. No anon or authenticated grant.';

alter table public.cassy_lessons enable row level security;
-- No policy: the service role, and staff through the definer functions below.
revoke all on table public.cassy_lessons from public, anon, authenticated;
grant select, insert, update, delete on table public.cassy_lessons to service_role;

-- 3. switch --------------------------------------------------------------------------------------------------------------------------------------
insert into public.app_settings (key, value) values ('cassy_learning', '{"capture": true}'::jsonb) on conflict (key) do nothing;

-- 4. what may not be stored or taught -------------------------------------------------------------------------------------------------------------
-- True for the words pin, pincode, p.i.n, passcode, password or passwd, or for a code of 4+ digits. Digits split by one space, dot, slash or dash are joined first,
-- so "12 34" and "4-8-1-5" count as 1234 and 4815. Only then are peso amounts set aside, and only those that cannot pass for a code: up to 3 digits, or written
-- with a thousands comma (centavos .00 or .50 are dropped first). So "PHP 800" and "PHP 1,691" pass while 4815 with a peso sign or "pesos" does not.
-- p_code_only (guest and bot text at capture): digits count only next to the word "code". {{WIFI_PASSWORD}} is not the word: "_" is part of a word here.
create or replace function public.s_cassy_text_blocked_v1(p_text text, p_code_only boolean default false)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select coalesce(p_text, '') ~* '\y(pins?|pin[[:space:]-]?codes?|p\.[[:space:]]?i\.[[:space:]]?n|pass[[:space:]-]?codes?|pass[[:space:]-]?words?|passwd)\y'
      or regexp_replace(
           regexp_replace(
             regexp_replace(
               regexp_replace(
                 regexp_replace(coalesce(p_text, ''), '((\yphp|₱)\s*(\d{1,3}(,\d{3})+|\d{1,3}))\.(00|50)(?![[:space:]./-]?\d)', '\1', 'gi'),
                 '(,\d{3}|\y\d{1,3})\.(00|50)(?=\s*pesos?\y)', '\1', 'gi'),
               '(\d)[[:space:]./\u2013\u2014-](?=\d)', '\1', 'g'),
             '(\yphp|₱)\s*(\d{1,3}(,\d{3})+|\d{1,3})(?!,?\d)', ' ', 'gi'),
           '\y(\d{1,3}(,\d{3})+|\d{1,3})\s*pesos?\y', ' ', 'gi')
         ~* case when p_code_only then '\ycodes?\y[^0-9.?!]{0,12}\d{4}|\d{4}[^0-9.?!]{0,12}\ycodes?\y' else '\d{4}' end
$$;

-- 5. capture -------------------------------------------------------------------------------------------------------------------------------------
create or replace function public.cassy_lesson_capture_v1(p_psid text, p_guest_text text, p_bot_text text, p_host_text text, p_flags text[] default '{}')
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare v_id uuid;
begin
  if nullif(btrim(p_psid), '') is null or nullif(btrim(p_host_text, E' \t\r\n'), '') is null then return null; end if;
  if not exists (select 1 from public.app_settings s where s.key = 'cassy_learning' and s.value -> 'capture' = 'true'::jsonb) then return null; end if;
  -- one lock for every lesson writer: two echoes of one thread cannot both pass the daily check, and the cap is counted once at a time
  perform pg_advisory_xact_lock(hashtextextended('cassy_lessons', 0));
  if exists (select 1 from public.cassy_lessons l
              where l.psid = p_psid and (l.created_at at time zone 'Asia/Manila')::date = (now() at time zone 'Asia/Manila')::date) then
    return null;
  end if;
  -- backstop behind the caller's masking, judged on the whole text before it is cut
  insert into public.cassy_lessons (psid, source, guest_text, bot_text, host_text, flags)
  values (p_psid, 'takeover',
          case when public.s_cassy_text_blocked_v1(p_guest_text, true) then '[access details, not stored]' else left(p_guest_text, 300) end,
          case when public.s_cassy_text_blocked_v1(p_bot_text, true) then '[access details, not stored]' else left(p_bot_text, 700) end,
          case when public.s_cassy_text_blocked_v1(p_host_text) then '[access details, not stored]' else left(p_host_text, 600) end,
          coalesce(p_flags, '{}'))
  returning id into v_id;
  -- status is repeated outside the sub-select so that a row decided while this waits on its lock is kept
  delete from public.cassy_lessons d
   where d.status = 'new'
     and d.id in (select l.id from public.cassy_lessons l where l.status = 'new'
                   order by (l.id = v_id) desc, l.created_at desc, l.id desc offset 40);
  return v_id;
end;
$$;

-- 6. staff ---------------------------------------------------------------------------------------------------------------------------------------
create or replace function public.cassy_lessons_list()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(public.current_staff_active(array['owner', 'admin']), false) then
    raise exception 'only an owner or admin can read Cassy lessons' using errcode = '42501';
  end if;
  return jsonb_build_object(
    'capture', exists (select 1 from public.app_settings s where s.key = 'cassy_learning' and s.value -> 'capture' = 'true'::jsonb),
    'lessons', coalesce((select jsonb_agg(jsonb_build_object(
                  'id', l.id, 'created_at', l.created_at, 'source', l.source, 'guest_text', l.guest_text, 'bot_text', l.bot_text, 'host_text', l.host_text,
                  'flags', to_jsonb(l.flags), 'status', l.status, 'topic', l.topic, 'decided_by', l.decided_by, 'decided_at', l.decided_at)
                  order by (l.status = 'new') desc, l.created_at desc, l.id)
                from public.cassy_lessons l), '[]'::jsonb),
    -- restore_id: the lesson 'restore' accepts for this topic (its newest teach not yet undone); null when there is nothing to undo
    'facts', coalesce((select jsonb_agg(jsonb_build_object(
                  'topic', f.topic, 'title', f.title, 'body', f.body, 'keywords', to_jsonb(f.keywords), 'tier', f.tier, 'is_active', f.is_active,
                  'can_restore', r.id is not null, 'restore_id', r.id) order by f.topic)
                from public.house_facts f
                left join lateral (select l.id from public.cassy_lessons l where l.topic = f.topic and l.status = 'taught' and l.restored_at is null
                                    order by l.decided_at desc, l.id desc limit 1) r on true
               where exists (select 1 from public.cassy_lessons l where l.topic = f.topic)), '[]'::jsonb));
end;
$$;

create or replace function public.cassy_lesson_decide(p_id uuid, p_decision text, p_topic text default null, p_title text default null,
                                                      p_body text default null, p_tier text default null, p_keywords text[] default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_l public.cassy_lessons%rowtype;
  v_f public.house_facts%rowtype;
  v_p public.house_facts%rowtype;
  v_had boolean;
  v_who text;
  v_topic text;
  v_title text;
  v_body text;
  v_tier text;
  v_kw text[];
  v_new_kw text[];
begin
  if not coalesce(public.current_staff_active(array['owner', 'admin']), false) then
    raise exception 'only an owner or admin can decide a Cassy lesson' using errcode = '42501';
  end if;
  if p_decision is null or p_decision not in ('teach', 'not_a_lesson', 'bug', 'retire', 'restore') then
    return jsonb_build_object('ok', false, 'reason', 'bad_decision');
  end if;
  v_who := public.bill_actor_name_v1(auth.uid());
  perform pg_advisory_xact_lock(hashtextextended('cassy_lessons', 0));
  select * into v_l from public.cassy_lessons where id = p_id for update;
  if not found then return jsonb_build_object('ok', false, 'reason', 'not_found'); end if;

  if p_decision in ('not_a_lesson', 'bug') then
    -- a taught row is the record of a fact: it never turns back into a row the retention job deletes
    if v_l.status = 'taught' then return jsonb_build_object('ok', false, 'reason', 'already_taught'); end if;
    update public.cassy_lessons set status = p_decision, decided_by = v_who, decided_at = clock_timestamp() where id = p_id;
    return jsonb_build_object('ok', true, 'status', p_decision, 'topic', null);
  end if;

  if p_decision = 'teach' then
    -- teaching over a live teach would lose the row it replaced; after a restore the lesson may be taught again
    if v_l.status = 'taught' and v_l.restored_at is null then return jsonb_build_object('ok', false, 'reason', 'already_taught'); end if;
    v_topic := btrim(coalesce(p_topic, ''));
    if v_topic !~ '^[a-z0-9]+(-[a-z0-9]+)*$' or char_length(v_topic) > 40 then return jsonb_build_object('ok', false, 'reason', 'bad_topic'); end if;
    select * into v_f from public.house_facts where topic = v_topic for update;
    v_had := found;
    v_title := coalesce(nullif(btrim(p_title, E' \t\r\n'), ''), v_f.title);
    if v_title is null or char_length(v_title) > 80 then return jsonb_build_object('ok', false, 'reason', 'bad_title'); end if;
    v_body := btrim(coalesce(p_body, ''), E' \t\r\n');
    if v_body = '' then return jsonb_build_object('ok', false, 'reason', 'bad_body'); end if;
    if char_length(v_body) > 1200 then return jsonb_build_object('ok', false, 'reason', 'body_too_long'); end if;
    -- a new topic with no tier gets the narrowest one, as the Telegram teach does
    v_tier := coalesce(nullif(btrim(p_tier), ''), v_f.tier, 'staff');
    if v_tier not in ('public', 'guest', 'staff') then return jsonb_build_object('ok', false, 'reason', 'bad_tier'); end if;
    select array_agg(k order by first_at) into v_new_kw
      from (select lower(btrim(u.w)) as k, min(u.i) as first_at from unnest(p_keywords) with ordinality u(w, i) where nullif(btrim(u.w), '') is not null group by 1) x;
    if cardinality(v_new_kw) > 25 then return jsonb_build_object('ok', false, 'reason', 'bad_keywords'); end if;
    if public.s_cassy_text_blocked_v1(v_title) or public.s_cassy_text_blocked_v1(v_body)
       or public.s_cassy_text_blocked_v1(array_to_string(v_new_kw, ' | '))
       or (v_tier = 'public' and position('{{WIFI_PASSWORD}}' in v_body) > 0) then
      return jsonb_build_object('ok', false, 'reason', 'secret_in_text');
    end if;
    v_kw := coalesce(v_new_kw, v_f.keywords);
    if v_kw is null then
      -- Cassy finds a fact only by its keywords: a new topic without any takes the longer words of its title
      select coalesce(array_agg(k), '{}') into v_kw
        from (select u.w as k from regexp_split_to_table(lower(v_title), '[^[:alnum:]-]+') with ordinality u(w, i)
               where char_length(u.w) > 2 group by u.w order by min(u.i) limit 25) x;
    end if;
    if v_tier in ('public', 'guest') and not coalesce(v_f.is_active and v_f.tier in ('public', 'guest'), false)
       and (select count(*) from public.house_facts where is_active and tier in ('public', 'guest')) >= 60 then
      return jsonb_build_object('ok', false, 'reason', 'facts_full');
    end if;
    insert into public.house_facts (topic, title, body, keywords, tier, is_active, updated_by, updated_at)
    values (v_topic, v_title, v_body, v_kw, v_tier, true, v_who, now())
    on conflict (topic) do update set title = excluded.title, body = excluded.body, keywords = excluded.keywords, tier = excluded.tier,
      is_active = true, updated_by = excluded.updated_by, updated_at = excluded.updated_at;
    update public.cassy_lessons
       set status = 'taught', topic = v_topic, prev = case when v_had then to_jsonb(v_f) end,
           taught = jsonb_build_object('title', v_title, 'body', v_body, 'keywords', to_jsonb(v_kw), 'tier', v_tier, 'is_active', true),
           decided_by = v_who, decided_at = clock_timestamp(), restored_at = null
     where id = p_id;
    return jsonb_build_object('ok', true, 'status', 'taught', 'topic', v_topic);
  end if;

  -- retire and restore: they change the fact; decided_by and decided_at stay those of the teach (their order is the undo order)
  if v_l.status <> 'taught' or v_l.topic is null then return jsonb_build_object('ok', false, 'reason', 'not_taught'); end if;
  if p_decision = 'restore' then
    if v_l.restored_at is not null then return jsonb_build_object('ok', false, 'reason', 'already_restored'); end if;
    if exists (select 1 from public.cassy_lessons n where n.topic = v_l.topic and n.status = 'taught' and n.restored_at is null
                and (n.decided_at, n.id) > (v_l.decided_at, v_l.id)) then
      return jsonb_build_object('ok', false, 'reason', 'not_latest');
    end if;
  end if;
  -- the fact must still be what this lesson wrote: an edit made elsewhere (the Telegram teach writes house_facts directly) is never overwritten or switched off
  select * into v_f from public.house_facts where topic = v_l.topic for update;
  if jsonb_build_object('title', v_f.title, 'body', v_f.body, 'keywords', to_jsonb(v_f.keywords), 'tier', v_f.tier, 'is_active', v_f.is_active)
     is distinct from v_l.taught then
    return jsonb_build_object('ok', false, 'reason', 'changed_since');
  end if;
  if p_decision = 'retire' or v_l.prev is null then
    update public.house_facts set is_active = false, updated_by = v_who, updated_at = now() where topic = v_l.topic;
  else
    v_p := jsonb_populate_record(null::public.house_facts, v_l.prev);
    if v_p.is_active and v_p.tier in ('public', 'guest') and not coalesce(v_f.is_active and v_f.tier in ('public', 'guest'), false)
       and (select count(*) from public.house_facts where is_active and tier in ('public', 'guest')) >= 60 then
      return jsonb_build_object('ok', false, 'reason', 'facts_full');
    end if;
    insert into public.house_facts (topic, title, body, keywords, tier, is_active, updated_by, updated_at)
    values (v_l.topic, v_p.title, v_p.body, v_p.keywords, v_p.tier, v_p.is_active, v_who, now())
    on conflict (topic) do update set title = excluded.title, body = excluded.body, keywords = excluded.keywords, tier = excluded.tier,
      is_active = excluded.is_active, updated_by = excluded.updated_by, updated_at = excluded.updated_at;
  end if;
  if p_decision = 'restore' then
    update public.cassy_lessons set restored_at = clock_timestamp() where id = p_id;
  else
    -- the switched-off fact is now what the newest live teach left behind, so that teach can still be restored
    update public.cassy_lessons set taught = taught || '{"is_active": false}'::jsonb
     where id = (select l.id from public.cassy_lessons l where l.topic = v_l.topic and l.status = 'taught' and l.restored_at is null
                  order by l.decided_at desc, l.id desc limit 1);
  end if;
  return jsonb_build_object('ok', true, 'status', 'taught', 'topic', v_l.topic);
end;
$$;

create or replace function public.cassy_learning_set(p_capture boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not coalesce(public.current_staff_active(array['owner', 'admin']), false) then
    raise exception 'only an owner or admin can switch Cassy learning' using errcode = '42501';
  end if;
  if p_capture is null then return jsonb_build_object('ok', false, 'reason', 'bad_value'); end if;
  insert into public.app_settings (key, value, updated_at) values ('cassy_learning', jsonb_build_object('capture', p_capture), now())
  on conflict (key) do update set value = excluded.value, updated_at = excluded.updated_at;
  return jsonb_build_object('ok', true, 'capture', p_capture);
end;
$$;

-- 7. the week ------------------------------------------------------------------------------------------------------------------------------------
create or replace function public.cassy_week_v1(p_since timestamptz)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'turns',  (select count(*) from concierge_turn_stats where at >= p_since and not probe),
    'linted', (select count(*) from concierge_turn_stats where at >= p_since and not probe and cardinality(lint) > 0),
    'rules',  coalesce((select jsonb_agg(jsonb_build_object('rule', r, 'n', n) order by n desc, r)
                from (select r, count(*) n from concierge_turn_stats, unnest(lint) r
                      where at >= p_since and not probe group by r order by n desc, r limit 2) x), '[]'::jsonb),
    'misses', (select count(*) from concierge_turn_stats where at >= p_since and not probe and house = 'miss'),
    'teach',  coalesce((select jsonb_agg(jsonb_build_object('words', miss, 'n', n) order by n desc, miss)
                from (select miss, count(*) n from concierge_turn_stats
                      where at >= p_since and not probe and house = 'miss' and coalesce(miss, '') <> ''
                      group by miss order by n desc, miss limit 3) x), '[]'::jsonb),
    'flagged', (select count(*) from concierge_turn_stats where at >= p_since and not probe and (cardinality(flags) > 0 or cardinality(lint) > 0)),
    'flag_counts', coalesce((select jsonb_agg(jsonb_build_object('flag', f, 'n', n) order by n desc, f)
                from (select f, count(*) n from concierge_turn_stats, unnest(flags) f
                      where at >= p_since and not probe group by f order by n desc, f limit 3) x), '[]'::jsonb),
    'takeovers',   (select count(*) from cassy_lessons where source = 'takeover' and created_at >= p_since),
    'lessons_new', (select count(*) from cassy_lessons where status = 'new')
  );
$$;

-- 8. nightly retention ---------------------------------------------------------------------------------------------------------------------------
-- The s96 wrapper plus the lesson purge (only a live teach is kept). Each purge has its own block, so one failing does not undo the other; any failure records 'failed' (no raise:
-- it would roll the heartbeat back) and returns -1.
create or replace function public.guest_retention_nightly_v1()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare v_n integer := 0; v_lessons integer; v_error text;
begin
  perform public.record_job_heartbeat('guest-retention-nightly', 'started');
  begin
    v_n := public.purge_guest_topics_v1();
  exception when others then
    v_error := 'TOPIC_PURGE_FAILED';
  end;
  begin
    delete from public.cassy_lessons where created_at < now() - interval '180 days' and not (status = 'taught' and restored_at is null);
    get diagnostics v_lessons = row_count;
  exception when others then
    v_error := coalesce(v_error, 'LESSON_PURGE_FAILED');
  end;
  if v_error is not null then
    perform public.record_job_heartbeat('guest-retention-nightly', 'failed', v_error);
    return -1;
  end if;
  perform public.record_job_heartbeat('guest-retention-nightly', 'succeeded');
  return v_n + v_lessons;
end;
$$;

-- 9. grants (restated in full, ML-21) ------------------------------------------------------------------------------------------------------------
revoke all on function public.cassy_lesson_capture_v1(text, text, text, text, text[]) from public, anon, authenticated, service_role;
grant execute on function public.cassy_lesson_capture_v1(text, text, text, text, text[]) to service_role;
revoke all on function public.s_cassy_text_blocked_v1(text, boolean) from public, anon, authenticated, service_role;
revoke all on function public.cassy_lessons_list() from public, anon, authenticated, service_role;
grant execute on function public.cassy_lessons_list() to authenticated;
revoke all on function public.cassy_lesson_decide(uuid, text, text, text, text, text, text[]) from public, anon, authenticated, service_role;
grant execute on function public.cassy_lesson_decide(uuid, text, text, text, text, text, text[]) to authenticated;
revoke all on function public.cassy_learning_set(boolean) from public, anon, authenticated, service_role;
grant execute on function public.cassy_learning_set(boolean) to authenticated;
revoke all on function public.cassy_week_v1(timestamptz) from public, anon, authenticated;
grant execute on function public.cassy_week_v1(timestamptz) to service_role;
revoke all on function public.guest_retention_nightly_v1() from public, anon, authenticated, service_role;

comment on function public.cassy_lesson_capture_v1(text, text, text, text, text[]) is 'Cassy learning: stores one masked takeover (null when off, blank, or this thread already has one today). service_role only.';
comment on function public.cassy_lesson_decide(uuid, text, text, text, text, text, text[]) is 'Cassy learning: teach, not_a_lesson, bug, retire, restore. Active owner or admin; returns {ok:true,status,topic} or {ok:false,reason}.';
comment on function public.guest_retention_nightly_v1() is 'S96 + cassy lessons: nightly (pg_cron guest-retention-nightly) purge of guest topics (365 days) and lessons never taught or since restored (180 days) with started / succeeded / failed heartbeats; returns rows deleted, or -1 after a failure.';
