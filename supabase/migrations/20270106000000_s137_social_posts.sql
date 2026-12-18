-- Session 137, item 4 Phase A (SQL, edge functions, Staff app): release s137_social_posts_20270106. Contract: social-contract.md "Database" (go-ahead Lloyd 2026-12-16 10:34Z).
-- NOT APPLIED. Rollback: supabase/rollbacks/20270106_s137_social_posts.sql. pgTAP: supabase/tests/database/s137_social_posts.sql.
-- One social post a week (Instagram, then the Facebook Page): drafted Monday 09:00 Manila by social-draft, edited, approved or skipped by an owner or admin in the Staff app Posts screen,
-- published by social-publish once approved and due. Nothing is ever published without an owner or admin approval.
--
-- WHAT IT ADDS
--   table  social_posts        one row per property and week (unique property_id, week_start; week_start is a Monday). kind tip | feature | guest_love (ISO week % 3 = 0 | 1 | 2).
--                              status draft | approved | skipped | publishing | published | failed. caption 1 to 2200 characters, hashtags at most 12, each #[A-Za-z0-9_]{1,40}, image_url https only.
--                              ig_container_id / ig_media_id / ig_permalink / fb_post_id / error / attempts: written by social-publish. approved_by/at, edited_by/at: the staff RPCs.
--                              RLS on; no grant to anon or authenticated; service_role select, insert, update (social-draft inserts, social-publish stamps). updated_at by trigger.
--   setting app_settings 'social' = {"on": true, "publish_live": false} (insert only when absent). publish_live stays false until the Meta steps are done (Lloyd's desktop chat flips it);
--                              social-publish caches ig_user_id in it. Closed to anon and every signed-in role by restrictive policies (pattern of guide_access, 20270103000000).
--   staff  (authenticated; gate current_staff_authorized('manage_operations', property): owner and admin only, the action of the owner settings save_reply_template_v1 and
--           kpi_target_set_v1; there is no manage_social action. Everyone else {ok:false, reason:'not_authorized'})
--          social_posts_list_v1(p_property_id)                         {ok, publish_live, to_approve:[post], scheduled:[post], posted:[post, newest 20], coming_up:[{week_start, kind, kind_label}]}.
--                                                                      to_approve = draft; scheduled = approved, publishing, failed; posted = published, skipped (status says which).
--                                                                      coming_up = the next two Mondays from today (Manila) that have no row.
--          social_post_save_v1(p_id, p_caption, p_hashtags, p_publish_at)  draft or approved only (an approved post goes back to draft: an edit needs a fresh approval). null = leave as is.
--                                                                      publish_at in the future and within 14 days. {ok:true, post, approval_reset} or {ok:false, reason: not_authorized |
--                                                                      not_found | locked | bad_caption | bad_hashtags | bad_time}.
--          social_post_decide_v1(p_id, p_action)                       approve (draft -> approved, stamps approved_by/at; a publish_at already past becomes now() + 5 minutes), skip (draft or
--                                                                      approved -> skipped), unapprove (approved -> draft), retry (failed -> approved: one more try, see below).
--                                                                      {ok:true, post} or {ok:false, reason: not_authorized | not_found | bad_action | bad_state}.
--   service social_due_v1(p_property_id default the house)          service_role only: approved rows with publish_at <= now() and attempts < 3, oldest first, at most 3.
--   internal (granted to nobody; the definer functions and the cron jobs run as the owner)
--          social_kind_v1(date)            tip | feature | guest_love by ISO week % 3.
--          social_kind_label_v1(text)      Stay tip | Room feature | Guest love.
--          social_post_json_v1(row)        the post object the Staff app reads.
--          social_cron_v1(text)            pg_cron social-draft-mon-0900 (Monday 01:00 UTC = 09:00 Manila) and social-publish-15m (every 15 minutes): net.http_post to that edge function with
--                                          x-cascade-cron-secret from vault secret cascade_cron_shared_secret, the pattern of supply_push_v1 (20270104000000). Only while the Cascade house
--                                          property exists and app_settings social.on is not false. No net, no vault secret: nothing, never an error.
-- Retry also frees a post left in publishing for over 15 minutes (the run stopped partway); the ids already saved keep Instagram and the Page from a second copy.
-- Retry: social_due_v1 picks attempts < 3 and a post fails at attempts = 3, so retry sets attempts to 2 (the count is kept as history, one more try per press) and clears the error.
-- NOT touched: every other table, setting and function.

begin;

-- 0. guards -----------------------------------------------------------------------------------------------------------------------------------------------------------------------
do $g$
declare r record;
begin
  for r in select * from (values ('public.properties'), ('public.app_settings'), ('public.staff_property_access')) t(rel) loop
    if to_regclass(r.rel) is null then raise exception using errcode = '55000', message = 's137: ' || r.rel || ' is missing: apply the earlier releases first'; end if;
  end loop;
  for r in select * from (values ('public.current_staff_authorized(text,uuid)'), ('public.manila_today()'), ('public.s_inventory_actor_name_v1(uuid)')) t(sig) loop
    if to_regprocedure(r.sig) is null then raise exception using errcode = '55000', message = 's137: ' || r.sig || ' is missing: apply the earlier releases first'; end if;
  end loop;
  if not (select c.relrowsecurity from pg_class c where c.oid = 'public.app_settings'::regclass) then
    raise exception using errcode = '55000', message = 's137: row level security is not enabled on public.app_settings, so the restrictive policies would not close the social key';
  end if;
  if to_regclass('public.social_posts') is not null and not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'social_posts' and column_name = 'fb_post_id') then
    raise exception using errcode = '55000', message = 's137: a public.social_posts table of another shape exists';
  end if;
end $g$;

-- 1. table ------------------------------------------------------------------------------------------------------------------------------------------------------------------------
-- hashtags: no function in the check (a check calls its functions as the writer, and the writer is service_role): at most 12, no null element, the tags joined by one space match the
-- tag pattern, and the joined text holds exactly one # per element (so one element can never carry two tags).
create table if not exists public.social_posts (
  id uuid primary key default gen_random_uuid(),
  property_id uuid not null references public.properties(id),
  week_start date not null check (extract(isodow from week_start) = 1),
  kind text not null check (kind in ('tip', 'feature', 'guest_love')),
  photo_key text not null check (char_length(photo_key) between 1 and 80),
  image_url text not null check (image_url like 'https://%' and char_length(image_url) <= 500),
  caption text not null check (char_length(caption) between 1 and 2200),
  hashtags text[] not null default '{}' check (
    cardinality(hashtags) <= 12 and array_position(hashtags, null) is null
    and array_to_string(hashtags, ' ') ~ '^(#[A-Za-z0-9_]{1,40}( #[A-Za-z0-9_]{1,40})*)?$'
    and char_length(array_to_string(hashtags, ' ')) - char_length(replace(array_to_string(hashtags, ' '), '#', '')) = cardinality(hashtags)),
  status text not null default 'draft' check (status in ('draft', 'approved', 'skipped', 'publishing', 'published', 'failed')),
  publish_at timestamptz not null,
  ig_container_id text check (ig_container_id is null or char_length(ig_container_id) between 1 and 80),
  ig_media_id text check (ig_media_id is null or char_length(ig_media_id) between 1 and 80),
  ig_permalink text check (ig_permalink is null or (ig_permalink like 'https://%' and char_length(ig_permalink) <= 500)),
  fb_post_id text check (fb_post_id is null or char_length(fb_post_id) between 1 and 120),
  error text check (error is null or char_length(error) between 1 and 300),
  attempts integer not null default 0 check (attempts between 0 and 10),
  approved_by uuid,
  approved_at timestamptz,
  edited_by uuid,
  edited_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint social_posts_week_uq unique (property_id, week_start)
);
create index if not exists social_posts_due_idx on public.social_posts(publish_at) where status = 'approved';
create index if not exists social_posts_list_idx on public.social_posts(property_id, status, publish_at);
alter table public.social_posts enable row level security;
revoke all on public.social_posts from public, anon, authenticated, service_role;
grant select, insert, update on public.social_posts to service_role;
drop policy if exists social_posts_service_all on public.social_posts;
create policy social_posts_service_all on public.social_posts for all to service_role using (true) with check (true);
comment on table public.social_posts is
  's137: one weekly social post per property (Instagram, then the Facebook Page). Inserted by social-draft and stamped by social-publish as service_role; edited, approved or skipped only through social_post_save_v1 / social_post_decide_v1 (owner, admin).';

create or replace function public.s_social_posts_touch_v1()
returns trigger language plpgsql set search_path = '' as $$
begin
  new.updated_at := now();
  return new;
end $$;
drop trigger if exists s_social_posts_touch on public.social_posts;
create trigger s_social_posts_touch before update on public.social_posts for each row execute function public.s_social_posts_touch_v1();

-- 2. the setting ------------------------------------------------------------------------------------------------------------------------------------------------------------------
insert into public.app_settings(key, value) values ('social', '{"on": true, "publish_live": false}'::jsonb) on conflict (key) do nothing;

-- social is read and written only by the server (and by hand in SQL): restrictive policies close the key to anon and to every signed-in role (pattern of guide_access, 20270103000000).
drop policy if exists app_settings_social_closed_anon on public.app_settings;
create policy app_settings_social_closed_anon on public.app_settings as restrictive for select to anon using (key <> 'social');
drop policy if exists app_settings_social_closed_sel on public.app_settings;
create policy app_settings_social_closed_sel on public.app_settings as restrictive for select to authenticated using (key <> 'social');
drop policy if exists app_settings_social_closed_ins on public.app_settings;
create policy app_settings_social_closed_ins on public.app_settings as restrictive for insert to authenticated with check (key <> 'social');
drop policy if exists app_settings_social_closed_upd on public.app_settings;
create policy app_settings_social_closed_upd on public.app_settings as restrictive for update to authenticated using (key <> 'social') with check (key <> 'social');
drop policy if exists app_settings_social_closed_del on public.app_settings;
create policy app_settings_social_closed_del on public.app_settings as restrictive for delete to authenticated using (key <> 'social');

-- 3. internal helpers (granted to nobody) -------------------------------------------------------------------------------------------------------------------------------------------
create or replace function public.social_kind_v1(p_week date)
returns text language sql immutable set search_path = '' as $$
  select (array['tip', 'feature', 'guest_love'])[(extract(week from p_week)::integer % 3) + 1];
$$;

create or replace function public.social_kind_label_v1(p_kind text)
returns text language sql immutable set search_path = '' as $$
  select case p_kind when 'tip' then 'Stay tip' when 'feature' then 'Room feature' when 'guest_love' then 'Guest love' end;
$$;

create or replace function public.social_post_json_v1(p public.social_posts)
returns jsonb language sql stable set search_path = '' as $$
  select jsonb_build_object('id', p.id, 'kind', p.kind, 'kind_label', public.social_kind_label_v1(p.kind), 'photo_key', p.photo_key, 'image_url', p.image_url,
                            'caption', p.caption, 'hashtags', to_jsonb(p.hashtags), 'status', p.status, 'publish_at', p.publish_at, 'approved_at', p.approved_at,
                            'approved_by_name', case when p.approved_by is null then null else coalesce(public.s_inventory_actor_name_v1(p.approved_by), 'Staff') end,
                            'ig_permalink', p.ig_permalink, 'fb_post_id', p.fb_post_id, 'error', p.error,
                            'stuck', p.status = 'publishing' and p.updated_at < now() - interval '15 minutes');
$$;

-- ask the edge function. Guarded and dynamic like supply_push_v1: no pg_net or no vault secret (a rehearsal copy) = nothing; only while the Cascade house property exists and the
-- social switch is not off. Never raises. true = the request was queued.
create or replace function public.social_cron_v1(p_fn text)
returns boolean language plpgsql volatile security definer set search_path = '' as $$
declare v_secret text;
begin
  if p_fn is null or p_fn not in ('social-draft', 'social-publish') then return false; end if;
  begin
    if to_regnamespace('net') is null or to_regclass('vault.decrypted_secrets') is null
       or not exists (select 1 from public.properties p where p.id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' and p.is_active)
       or coalesce((select a.value ->> 'on' from public.app_settings a where a.key = 'social'), 'true') = 'false' then
      return false;
    end if;
    execute $q$select decrypted_secret from vault.decrypted_secrets where name = 'cascade_cron_shared_secret' limit 1$q$ into v_secret;
    if coalesce(v_secret, '') = '' then return false; end if;
    perform net.http_post(
      url := 'https://qkgfhsdppslwunarczeq.supabase.co/functions/v1/' || p_fn,
      headers := jsonb_build_object('Content-Type', 'application/json', 'x-cascade-cron-secret', v_secret),
      body := jsonb_build_object('source', 'cron'),
      timeout_milliseconds := 60000);
    return true;
  exception when others then
    raise warning 'social_cron_v1: could not queue % (%)', p_fn, sqlstate;
    return false;
  end;
end $$;

-- 4. social_posts_list_v1 ---------------------------------------------------------------------------------------------------------------------------------------------------------
create or replace function public.social_posts_list_v1(p_property_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_today date := public.manila_today(); v_first date;
begin
  if auth.uid() is null or p_property_id is null or not coalesce(public.current_staff_authorized('manage_operations', p_property_id), false) then
    return jsonb_build_object('ok', false, 'reason', 'not_authorized');
  end if;
  v_first := v_today + ((8 - extract(isodow from v_today)::integer) % 7); -- today when today is a Monday, else the next Monday
  return jsonb_build_object(
    'ok', true,
    'publish_live', coalesce((select (a.value ->> 'publish_live')::boolean from public.app_settings a where a.key = 'social'), false),
    'to_approve', coalesce((select jsonb_agg(public.social_post_json_v1(p) order by p.publish_at, p.id) from public.social_posts p
                             where p.property_id = p_property_id and p.status = 'draft'), '[]'::jsonb),
    'scheduled', coalesce((select jsonb_agg(public.social_post_json_v1(p) order by p.publish_at, p.id) from public.social_posts p
                            where p.property_id = p_property_id and p.status in ('approved', 'publishing', 'failed')), '[]'::jsonb),
    'posted', coalesce((select jsonb_agg(public.social_post_json_v1(x) order by x.publish_at desc, x.id)
                          from (select p.* from public.social_posts p where p.property_id = p_property_id and p.status in ('published', 'skipped')
                                 order by p.publish_at desc, p.id limit 20) x), '[]'::jsonb),
    'coming_up', coalesce((select jsonb_agg(jsonb_build_object('week_start', m.d, 'kind', public.social_kind_v1(m.d), 'kind_label', public.social_kind_label_v1(public.social_kind_v1(m.d)))
                                            order by m.d)
                             from (select g.d::date d from generate_series(v_first::timestamp, (v_first + 42)::timestamp, interval '7 days') g(d)
                                    where not exists (select 1 from public.social_posts p where p.property_id = p_property_id and p.week_start = g.d::date)
                                    order by g.d limit 2) m), '[]'::jsonb));
end $$;

-- 5. social_post_save_v1 ----------------------------------------------------------------------------------------------------------------------------------------------------------
-- A missing post is judged on the caller's own first property, so "not_found" is never shown to someone who could not edit anything (the s136 rule).
create or replace function public.social_post_save_v1(p_id uuid, p_caption text, p_hashtags text[], p_publish_at timestamptz)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); p public.social_posts%rowtype; v_caption text; v_tags text[]; v_at timestamptz; v_reset boolean;
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  select * into p from public.social_posts s where s.id = p_id for update;
  if not found then
    if coalesce(public.current_staff_authorized('manage_operations', (select s.property_id from public.staff_property_access s where s.user_id = v_uid order by s.property_id limit 1)), false) then
      return jsonb_build_object('ok', false, 'reason', 'not_found');
    end if;
    return jsonb_build_object('ok', false, 'reason', 'not_authorized');
  end if;
  if not coalesce(public.current_staff_authorized('manage_operations', p.property_id), false) then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if p.status not in ('draft', 'approved') then return jsonb_build_object('ok', false, 'reason', 'locked'); end if;
  v_caption := coalesce(btrim(p_caption), p.caption);
  if char_length(v_caption) not between 1 and 2200 then return jsonb_build_object('ok', false, 'reason', 'bad_caption'); end if;
  v_tags := coalesce(p_hashtags, p.hashtags);
  if cardinality(v_tags) > 12 or array_position(v_tags, null) is not null
     or exists (select 1 from unnest(v_tags) t where t !~ '^#[A-Za-z0-9_]{1,40}$') then
    return jsonb_build_object('ok', false, 'reason', 'bad_hashtags');
  end if;
  v_at := coalesce(p_publish_at, p.publish_at);
  if p_publish_at is not null and (p_publish_at <= now() or p_publish_at > now() + interval '14 days') then
    return jsonb_build_object('ok', false, 'reason', 'bad_time');
  end if;
  v_reset := p.status = 'approved';
  update public.social_posts
     set caption = v_caption, hashtags = v_tags, publish_at = v_at, status = 'draft', approved_by = null, approved_at = null, error = null,
         edited_by = v_uid, edited_at = now()
   where id = p_id returning * into p;
  return jsonb_build_object('ok', true, 'post', public.social_post_json_v1(p), 'approval_reset', v_reset);
end $$;

-- 6. social_post_decide_v1 --------------------------------------------------------------------------------------------------------------------------------------------------------
create or replace function public.social_post_decide_v1(p_id uuid, p_action text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_uid uuid := auth.uid(); p public.social_posts%rowtype;
begin
  if v_uid is null then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  select * into p from public.social_posts s where s.id = p_id for update;
  if not found then
    if coalesce(public.current_staff_authorized('manage_operations', (select s.property_id from public.staff_property_access s where s.user_id = v_uid order by s.property_id limit 1)), false) then
      return jsonb_build_object('ok', false, 'reason', 'not_found');
    end if;
    return jsonb_build_object('ok', false, 'reason', 'not_authorized');
  end if;
  if not coalesce(public.current_staff_authorized('manage_operations', p.property_id), false) then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if p_action is null or p_action not in ('approve', 'skip', 'unapprove', 'retry') then return jsonb_build_object('ok', false, 'reason', 'bad_action'); end if;
  if (p_action = 'approve' and p.status <> 'draft') or (p_action = 'skip' and p.status not in ('draft', 'approved'))
     or (p_action = 'unapprove' and p.status <> 'approved') or (p_action = 'retry' and not (p.status = 'failed' or (p.status = 'publishing' and p.updated_at < now() - interval '15 minutes'))) then
    return jsonb_build_object('ok', false, 'reason', 'bad_state', 'status', p.status);
  end if;
  if p_action = 'approve' then
    update public.social_posts set status = 'approved', approved_by = v_uid, approved_at = now(), error = null,
           publish_at = case when publish_at <= now() then now() + interval '5 minutes' else publish_at end
     where id = p_id returning * into p;
  elsif p_action = 'skip' then
    update public.social_posts set status = 'skipped' where id = p_id returning * into p;
  elsif p_action = 'unapprove' then
    update public.social_posts set status = 'draft', approved_by = null, approved_at = null, error = null where id = p_id returning * into p;
  else
    update public.social_posts set status = 'approved', attempts = least(attempts, 2), error = null where id = p_id returning * into p;
  end if;
  return jsonb_build_object('ok', true, 'post', public.social_post_json_v1(p));
end $$;

-- 7. social_due_v1 (service_role) ---------------------------------------------------------------------------------------------------------------------------------------------------
create or replace function public.social_due_v1(p_property_id uuid default '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd')
returns setof public.social_posts language sql stable security definer set search_path = '' as $$
  select p.* from public.social_posts p
   where p.property_id = p_property_id and p.status = 'approved' and p.publish_at <= now() and p.attempts < 3
   order by p.publish_at, p.id limit 3;
$$;

-- 8. jobs -------------------------------------------------------------------------------------------------------------------------------------------------------------------------
-- Times are Manila, cron is UTC. Where pg_cron is absent (a rehearsal copy) nothing is scheduled.
do $cron$
declare r record;
begin
  if to_regclass('cron.job') is null then
    raise notice 'pg_cron absent (rehearsal copy) - the s137 social jobs are not scheduled';
    return;
  end if;
  for r in select * from (values ('social-draft-mon-0900', '0 1 * * 1', 'select public.social_cron_v1(''social-draft'')'),
                                  ('social-publish-15m', '*/15 * * * *', 'select public.social_cron_v1(''social-publish'')')) t(name, cron, cmd) loop
    if exists (select 1 from cron.job where jobname = r.name) then perform cron.unschedule(r.name); end if;
    perform cron.schedule(r.name, r.cron, r.cmd);
  end loop;
end $cron$;

-- 9. grants (ML-21) -------------------------------------------------------------------------------------------------------------------------------------------------------------
revoke all on function public.s_social_posts_touch_v1() from public, anon, authenticated, service_role;
revoke all on function public.social_kind_v1(date) from public, anon, authenticated, service_role;
revoke all on function public.social_kind_label_v1(text) from public, anon, authenticated, service_role;
revoke all on function public.social_post_json_v1(public.social_posts) from public, anon, authenticated, service_role;
revoke all on function public.social_cron_v1(text) from public, anon, authenticated, service_role;
revoke all on function public.social_due_v1(uuid) from public, anon, authenticated, service_role;
revoke all on function public.social_posts_list_v1(uuid) from public, anon, service_role;
revoke all on function public.social_post_save_v1(uuid, text, text[], timestamptz) from public, anon, service_role;
revoke all on function public.social_post_decide_v1(uuid, text) from public, anon, service_role;
grant execute on function public.social_due_v1(uuid) to service_role;
grant execute on function public.social_posts_list_v1(uuid) to authenticated;
grant execute on function public.social_post_save_v1(uuid, text, text[], timestamptz) to authenticated;
grant execute on function public.social_post_decide_v1(uuid, text) to authenticated;

comment on function public.social_posts_list_v1(uuid) is 's137: manage_operations (owner, admin). {ok, publish_live, to_approve (draft), scheduled (approved, publishing, failed), posted (published, skipped; newest 20), coming_up (next two Mondays without a row)} or {ok:false, reason:not_authorized}.';
comment on function public.social_post_save_v1(uuid, text, text[], timestamptz) is 's137: manage_operations. Edit a draft or approved post (approved goes back to draft); null = leave as is; publish_at in the future, within 14 days. {ok:true, post, approval_reset} or {ok:false, reason: not_authorized | not_found | locked | bad_caption | bad_hashtags | bad_time}.';
comment on function public.social_post_decide_v1(uuid, text) is 's137: manage_operations. approve (draft), skip (draft, approved), unapprove (approved), retry (failed, or publishing for over 15 minutes: one more try). {ok:true, post} or {ok:false, reason: not_authorized | not_found | bad_action | bad_state}.';
comment on function public.social_due_v1(uuid) is 's137: service_role (social-publish). Approved posts of the property (default the Cascade house) with publish_at <= now() and attempts < 3, oldest first, at most 3.';
comment on function public.social_cron_v1(text) is 's137: internal, pg_cron social-draft-mon-0900 and social-publish-15m. net.http_post to the edge function with the vault cron secret; nothing without net, the secret, the house property or with social.on false.';

-- forward check --------------------------------------------------------------------------------------------------------------------------------------------------------------
do $f$
begin
  if not (select relrowsecurity from pg_class where oid = 'public.social_posts'::regclass) then raise exception 's137: RLS is not on for social_posts'; end if;
  if has_table_privilege('anon', 'public.social_posts', 'select') or has_table_privilege('authenticated', 'public.social_posts', 'select')
     or has_table_privilege('authenticated', 'public.social_posts', 'update') or has_table_privilege('service_role', 'public.social_posts', 'delete') then
    raise exception 's137: a role holds a social_posts privilege it must not'; end if;
  if has_function_privilege('authenticated', 'public.social_cron_v1(text)', 'execute') or has_function_privilege('service_role', 'public.social_cron_v1(text)', 'execute')
     or has_function_privilege('authenticated', 'public.social_due_v1(uuid)', 'execute') or has_function_privilege('anon', 'public.social_posts_list_v1(uuid)', 'execute') then
    raise exception 's137: an API role can run an internal social function'; end if;
  if not exists (select 1 from public.app_settings where key = 'social') then raise exception 's137: app_settings social is missing'; end if;
end $f$;

commit;
