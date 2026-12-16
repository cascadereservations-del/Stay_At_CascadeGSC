-- Session 137 (item 4 Phase A, SQL): release s137_social_posts_20270106. Contract: social-contract.md "Database".
-- The table checks (kind, Monday, https image, caption length, hashtags), one post per property and week, RLS and grants, the closed social setting, the RPC gates
-- (manage_operations: owner and admin pass, cleaner, finance, a stranger and anon are refused), the list buckets and coming_up, an edit resets an approval, every decide
-- transition, the due selector, the kind rotation and the cron helper's refusals. Every expected value is worked out in the comment above its block.
-- Synthetic fixtures only (uuids e1370000-..., properties ...b1 and ...b2, names "Zz ..."), never the Cascade house property, so social_cron_v1 never asks the live functions.
-- Weeks of the fixtures are fixed in 2030 and 2031; coming_up and the time checks read today's Manila date and now(), as the functions do.
-- Nothing in this file can run without a Postgres that holds the Cascade schema: it is run by the rehearsal (scripts/recovery/p6/migration-rehearsal-on-host.sh <backup> <release.json> <this file>).
begin;
select plan(94);

-- baseline grants a --no-acl restore lacks (idempotent, rolled back with the suite)
do $sr$ begin if not (select rolbypassrls from pg_roles where rolname = 'service_role') then alter role service_role bypassrls; end if; end $sr$;
grant usage on schema public, auth to anon, authenticated, service_role;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;
grant execute on function public.current_staff_authorized(text, uuid) to authenticated, service_role;

create function pg_temp.id(p text) returns uuid language sql immutable as $$ select ('e1370000-0000-4000-8000-0000000000' || p)::uuid $$;
create function pg_temp.as_user(p_uid uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated', 'aal', 'aal1', 'iat', 1790000000)::text, true),
         set_config('role', 'authenticated', true);
$$;
create function pg_temp.as_anon() returns void language sql as $$
  select set_config('request.jwt.claims', '{}', true), set_config('role', 'anon', true);
$$;
create function pg_temp.as_service() returns void language sql as $$
  select set_config('request.jwt.claims', '{"role":"service_role"}', true), set_config('role', 'service_role', true);
$$;
create function pg_temp.try(p text) returns jsonb language plpgsql as $f$
declare r jsonb;
begin
  execute p into r;
  return coalesce(r, 'null'::jsonb);
exception when others then
  return jsonb_build_object('err', sqlstate);
end $f$;
-- one post row as the owner; the fields a check must refuse come in through p_set
create function pg_temp.ins(p_set text) returns jsonb language sql as $$
  select pg_temp.try(format('insert into public.social_posts(property_id, week_start, kind, photo_key, image_url, caption, hashtags, publish_at) select %s returning jsonb_build_object(''id'', id)',
                            p_set))
$$;
create function pg_temp.good(p_week text, p_over text default '') returns text language sql as $$
  select format('%L::uuid, %L::date, ''tip'', ''living'', ''https://example.invalid/a.jpg'', ''Zz caption'', array[''#CascadeHideaway''], now() + interval ''2 days''', pg_temp.id('b1'), p_week) || p_over
$$;
create function pg_temp.list(p_prop uuid) returns jsonb language sql as $$ select pg_temp.try(format('select public.social_posts_list_v1(%L)', p_prop)) $$;
create function pg_temp.save(p_id uuid, p_caption text, p_tags text[], p_at timestamptz) returns jsonb language sql as $$
  select pg_temp.try(format('select public.social_post_save_v1(%L, %L, %L::text[], %L::timestamptz)', p_id, p_caption, p_tags, p_at))
$$;
create function pg_temp.decide(p_id uuid, p_action text) returns jsonb language sql as $$ select pg_temp.try(format('select public.social_post_decide_v1(%L, %L)', p_id, p_action)) $$;
-- reads a post as the owner, for the checks made while a staff role is set (the API roles hold no table privilege)
create function pg_temp.r(p_id uuid) returns setof public.social_posts language sql stable security definer as $$ select * from public.social_posts where id = p_id $$;
-- the two Mondays after the first Monday from today (Manila), with their kinds, read as the owner (the kind helpers are closed to the API roles)
create function pg_temp.coming() returns jsonb language sql stable security definer as $$
  select jsonb_agg(jsonb_build_object('week_start', d, 'kind', public.social_kind_v1(d), 'kind_label', public.social_kind_label_v1(public.social_kind_v1(d))) order by d)
    from (select public.manila_today() + ((8 - extract(isodow from public.manila_today())::integer) % 7) + n * 7 d from generate_series(1, 2) n) x
$$;
create function pg_temp.st(p_id uuid) returns text language sql stable as $$ select status from pg_temp.r(p_id) $$;

-- fixtures: b1 holds the posts, b2 is a property the admin cannot reach
insert into public.properties(id, name, is_active) values (pg_temp.id('b1'), 'Zz S137 one', true), (pg_temp.id('b2'), 'Zz S137 two', true);
insert into auth.users(id, email, raw_user_meta_data) values
  (pg_temp.id('a1'), 'zz.s137.admin@example.invalid', '{"display_name":"Alma Zz"}'),
  (pg_temp.id('a2'), 'zz.s137.owner@example.invalid', '{"display_name":"Olga Zz"}'),
  (pg_temp.id('c1'), 'zz.s137.cleaner@example.invalid', '{"display_name":"Marta Zz"}'),
  (pg_temp.id('f1'), 'zz.s137.finance@example.invalid', '{"display_name":"Fe Zz"}'),
  (pg_temp.id('e1'), 'zz.s137.none@example.invalid', '{}');
insert into public.staff_access_profiles(user_id, role, disabled_at) values
  (pg_temp.id('a1'), 'admin', null), (pg_temp.id('a2'), 'owner', null), (pg_temp.id('c1'), 'cleaner', null), (pg_temp.id('f1'), 'finance', null);
insert into public.staff_property_access(user_id, property_id) values (pg_temp.id('a1'), pg_temp.id('b1')), (pg_temp.id('c1'), pg_temp.id('b1')), (pg_temp.id('f1'), pg_temp.id('b1'));

-- 1. shape ------------------------------------------------------------------------------------------------------------------------------------------------------------------------
select ok((select relrowsecurity from pg_class where oid = 'public.social_posts'::regclass), 'social_posts: RLS on');
select ok(not has_table_privilege('anon', 'public.social_posts', 'select') and not has_table_privilege('authenticated', 'public.social_posts', 'select')
      and not has_table_privilege('authenticated', 'public.social_posts', 'insert') and not has_table_privilege('authenticated', 'public.social_posts', 'update'),
  'social_posts: anon and authenticated hold nothing');
select ok(has_table_privilege('service_role', 'public.social_posts', 'select') and has_table_privilege('service_role', 'public.social_posts', 'insert')
      and has_table_privilege('service_role', 'public.social_posts', 'update') and not has_table_privilege('service_role', 'public.social_posts', 'delete'),
  'social_posts: service_role select, insert, update, never delete');
select is((select column_default from information_schema.columns where table_schema = 'public' and table_name = 'social_posts' and column_name = 'status'), '''draft''::text',
  'social_posts: status defaults to draft');
select is((select column_default from information_schema.columns where table_schema = 'public' and table_name = 'social_posts' and column_name = 'attempts'), '0',
  'social_posts: attempts defaults to 0');

-- 2. table checks (23514) ---------------------------------------------------------------------------------------------------------------------------------------------------------
-- 2030-03-04 and 2030-03-11 are Mondays; 2030-03-05 is a Tuesday
select ok(pg_temp.ins(pg_temp.good('2030-03-04')) ? 'id', 'checks: a good post inserts');
select is(pg_temp.ins(pg_temp.good('2030-03-05')), '{"err":"23514"}'::jsonb, 'checks: week_start must be a Monday');
select is(pg_temp.ins(replace(pg_temp.good('2030-03-11'), '''tip''', '''promo''')), '{"err":"23514"}'::jsonb, 'checks: kind is tip, feature or guest_love');
select is(pg_temp.ins(replace(pg_temp.good('2030-03-11'), 'https://example', 'http://example')), '{"err":"23514"}'::jsonb, 'checks: image_url must be https');
select is(pg_temp.ins(replace(pg_temp.good('2030-03-11'), '''Zz caption''', '''''')), '{"err":"23514"}'::jsonb, 'checks: an empty caption is refused');
select is(pg_temp.ins(replace(pg_temp.good('2030-03-11'), '''Zz caption''', 'repeat(''x'', 2201)')), '{"err":"23514"}'::jsonb, 'checks: a caption over 2200 characters is refused');
select ok(pg_temp.ins(replace(pg_temp.good('2030-03-11'), '''Zz caption''', 'repeat(''x'', 2200)')) ? 'id', 'checks: a caption of exactly 2200 characters is taken');
select is(pg_temp.ins(replace(pg_temp.good('2030-03-18'), 'array[''#CascadeHideaway'']', '(select array_agg(''#T'' || g) from generate_series(1, 13) g)')), '{"err":"23514"}'::jsonb,
  'checks: 13 hashtags are refused');
select ok(pg_temp.ins(replace(pg_temp.good('2030-03-18'), 'array[''#CascadeHideaway'']', '(select array_agg(''#T'' || g) from generate_series(1, 12) g)')) ? 'id',
  'checks: 12 hashtags are taken');
select is(pg_temp.ins(replace(pg_temp.good('2030-03-25'), '''#CascadeHideaway''', '''CascadeHideaway''')), '{"err":"23514"}'::jsonb, 'checks: a tag needs its #');
select is(pg_temp.ins(replace(pg_temp.good('2030-03-25'), '''#CascadeHideaway''', '''#Cascade-Hideaway''')), '{"err":"23514"}'::jsonb, 'checks: a tag is letters, digits and _ only');
select is(pg_temp.ins(replace(pg_temp.good('2030-03-25'), '''#CascadeHideaway''', '''#GenSan #PH''')), '{"err":"23514"}'::jsonb, 'checks: one element never carries two tags');
select is(pg_temp.ins(replace(pg_temp.good('2030-03-25'), '''#CascadeHideaway''', '''#'' || repeat(''a'', 41)')), '{"err":"23514"}'::jsonb, 'checks: a tag is at most 40 characters after #');
select is(pg_temp.ins(replace(pg_temp.good('2030-03-25'), 'array[''#CascadeHideaway'']', 'array[''#A'', null]')), '{"err":"23514"}'::jsonb, 'checks: no null tag');
select is(pg_temp.ins(replace(pg_temp.good('2030-03-25'), 'array[''#CascadeHideaway'']', 'array[''#A'', '''']')), '{"err":"23514"}'::jsonb, 'checks: no empty tag');
select ok(pg_temp.ins(replace(pg_temp.good('2030-03-25'), 'array[''#CascadeHideaway'']', '''{}''::text[]')) ? 'id', 'checks: no hashtags at all is taken');
select is(pg_temp.try(format('update public.social_posts set status = ''live'' where property_id = %L and week_start = ''2030-03-04'' returning jsonb_build_object(''x'', 1)', pg_temp.id('b1'))),
  '{"err":"23514"}'::jsonb, 'checks: status is one of the six');

-- 3. one post per property and week -----------------------------------------------------------------------------------------------------------------------------------------
select is(pg_temp.ins(pg_temp.good('2030-03-04')), '{"err":"23505"}'::jsonb, 'unique: a second post for the same week is refused');
select ok(pg_temp.ins(replace(pg_temp.good('2030-03-04'), format('%L::uuid', pg_temp.id('b1')), format('%L::uuid', pg_temp.id('b2')))) ? 'id', 'unique: the same week on another property is taken');
delete from public.social_posts where property_id in (pg_temp.id('b1'), pg_temp.id('b2'));

-- the posts the RPC blocks use (b1 unless said):
--   p1 draft     2030-04-01  publish in 2 days         p2 approved  2030-04-08  publish in 3 days     p3 failed  2030-04-15  attempts 3, error
--   p4 published 2030-04-22                            p5 skipped   2030-04-29                        p6 draft   2030-05-06  publish already past
--   p7 publishing 2030-05-13                           p8 draft on b2 2030-04-01
insert into public.social_posts(id, property_id, week_start, kind, photo_key, image_url, caption, hashtags, status, publish_at, attempts, error, ig_permalink, approved_by, approved_at) values
  (pg_temp.id('01'), pg_temp.id('b1'), '2030-04-01', 'feature', 'bedroom', 'https://example.invalid/1.jpg', 'Zz one', array['#CascadeHideaway'], 'draft', now() + interval '2 days', 0, null, null, null, null),
  (pg_temp.id('02'), pg_temp.id('b1'), '2030-04-08', 'guest_love', 'living', 'https://example.invalid/2.jpg', 'Zz two', array['#GenSan'], 'approved', now() + interval '3 days', 0, null, null, pg_temp.id('a2'), now() - interval '1 hour'),
  (pg_temp.id('03'), pg_temp.id('b1'), '2030-04-15', 'tip', 'kitchen', 'https://example.invalid/3.jpg', 'Zz three', '{}', 'failed', now() - interval '1 day', 3, 'meta_190', null, pg_temp.id('a2'), now() - interval '2 days'),
  (pg_temp.id('04'), pg_temp.id('b1'), '2030-04-22', 'feature', 'bath', 'https://example.invalid/4.jpg', 'Zz four', '{}', 'published', now() - interval '3 days', 1, null, 'https://www.instagram.com/p/zz/', pg_temp.id('a2'), now() - interval '4 days'),
  (pg_temp.id('05'), pg_temp.id('b1'), '2030-04-29', 'guest_love', 'porch', 'https://example.invalid/5.jpg', 'Zz five', '{}', 'skipped', now() - interval '5 days', 0, null, null, null, null),
  (pg_temp.id('06'), pg_temp.id('b1'), '2030-05-06', 'tip', 'desk', 'https://example.invalid/6.jpg', 'Zz six', '{}', 'draft', now() - interval '1 hour', 0, null, null, null, null),
  (pg_temp.id('07'), pg_temp.id('b1'), '2030-05-13', 'feature', 'bed', 'https://example.invalid/7.jpg', 'Zz seven', '{}', 'publishing', now() - interval '10 minutes', 1, null, null, pg_temp.id('a2'), now() - interval '1 day'),
  (pg_temp.id('08'), pg_temp.id('b2'), '2030-04-01', 'feature', 'bedroom', 'https://example.invalid/8.jpg', 'Zz eight', '{}', 'draft', now() + interval '2 days', 0, null, null, null, null);
-- this week's (or next) Monday holds a post too, so coming_up starts one week later
insert into public.social_posts(property_id, week_start, kind, photo_key, image_url, caption, publish_at)
select pg_temp.id('b1'), m, public.social_kind_v1(m), 'living', 'https://example.invalid/m.jpg', 'Zz this week', now() + interval '1 day'
  from (select public.manila_today() + ((8 - extract(isodow from public.manila_today())::integer) % 7) m) x;

-- 4. the setting ------------------------------------------------------------------------------------------------------------------------------------------------------------------
select is((select value from public.app_settings where key = 'social') - 'ig_user_id', '{"on": true, "publish_live": false}'::jsonb, 'setting: social = on, publish_live false');
select pg_temp.as_anon();
select is((select count(*)::integer from public.app_settings where key = 'social'), 0, 'setting: anon cannot read the social key');
select pg_temp.as_user(pg_temp.id('a2'));
select is((select count(*)::integer from public.app_settings where key = 'social'), 0, 'setting: a signed-in owner cannot read the social key from the table');
select is(pg_temp.try('update public.app_settings set value = ''{"on":true,"publish_live":true}'' where key = ''social'' returning jsonb_build_object(''x'', 1)'), 'null'::jsonb,
  'setting: a signed-in owner cannot flip publish_live from the table');
reset role;
select is((select value ->> 'publish_live' from public.app_settings where key = 'social'), 'false', 'setting: publish_live is still false');

-- 5. gates ------------------------------------------------------------------------------------------------------------------------------------------------------------------------
select pg_temp.as_anon();
select is(pg_temp.list(pg_temp.id('b1')), '{"err":"42501"}'::jsonb, 'gate: anon cannot run social_posts_list_v1');
select is(pg_temp.decide(pg_temp.id('01'), 'approve'), '{"err":"42501"}'::jsonb, 'gate: anon cannot run social_post_decide_v1');
select pg_temp.as_user(pg_temp.id('c1'));
select is(pg_temp.list(pg_temp.id('b1')), '{"ok":false,"reason":"not_authorized"}'::jsonb, 'gate: a cleaner is refused the list');
select is(pg_temp.save(pg_temp.id('01'), 'Zz new', null, null), '{"ok":false,"reason":"not_authorized"}'::jsonb, 'gate: a cleaner is refused an edit');
select is(pg_temp.decide(pg_temp.id('01'), 'approve'), '{"ok":false,"reason":"not_authorized"}'::jsonb, 'gate: a cleaner is refused an approval');
select is(pg_temp.decide(gen_random_uuid(), 'approve'), '{"ok":false,"reason":"not_authorized"}'::jsonb, 'gate: a cleaner never learns that a post is missing');
select pg_temp.as_user(pg_temp.id('f1'));
select is(pg_temp.list(pg_temp.id('b1')), '{"ok":false,"reason":"not_authorized"}'::jsonb, 'gate: finance is refused the list');
select is(pg_temp.decide(pg_temp.id('01'), 'skip'), '{"ok":false,"reason":"not_authorized"}'::jsonb, 'gate: finance is refused a skip');
select pg_temp.as_user(pg_temp.id('e1'));
select is(pg_temp.list(pg_temp.id('b1')), '{"ok":false,"reason":"not_authorized"}'::jsonb, 'gate: a user without a staff profile is refused');
select pg_temp.as_user(pg_temp.id('a1'));
select is(pg_temp.list(pg_temp.id('b2')), '{"ok":false,"reason":"not_authorized"}'::jsonb, 'gate: an admin is refused a property outside their access');
select is(pg_temp.decide(pg_temp.id('08'), 'approve'), '{"ok":false,"reason":"not_authorized"}'::jsonb, 'gate: an admin cannot approve a post of another property');
select is(pg_temp.st(pg_temp.id('08')), 'draft', 'gate: that post is still a draft');
select pg_temp.as_user(pg_temp.id('a2'));
select is(pg_temp.list(pg_temp.id('b2')) ->> 'ok', 'true', 'gate: an owner reads every property');

-- 6. the list ---------------------------------------------------------------------------------------------------------------------------------------------------------------------
-- b1: to_approve = p1 (in 2 days), the this-week post (in 1 day), p6 (past): ordered by publish_at = p6, this week, p1. scheduled = p3 (past), p7 (10 minutes ago), p2: p3, p7, p2.
-- posted = p4 (3 days ago), p5 (5 days ago): p4, p5.
select pg_temp.as_user(pg_temp.id('a1'));
select is(pg_temp.list(pg_temp.id('b1')) ->> 'publish_live', 'false', 'list: publish_live false');
select is((select jsonb_agg(e ->> 'caption') from jsonb_array_elements(pg_temp.list(pg_temp.id('b1')) -> 'to_approve') e), '["Zz six","Zz this week","Zz one"]'::jsonb,
  'list: to_approve = the drafts, soonest first');
select is((select jsonb_agg(e ->> 'status') from jsonb_array_elements(pg_temp.list(pg_temp.id('b1')) -> 'scheduled') e), '["failed","publishing","approved"]'::jsonb,
  'list: scheduled = approved, publishing and failed, soonest first');
select is((select jsonb_agg(e ->> 'status') from jsonb_array_elements(pg_temp.list(pg_temp.id('b1')) -> 'posted') e), '["published","skipped"]'::jsonb,
  'list: posted = published and skipped, newest first');
select is((select e from jsonb_array_elements(pg_temp.list(pg_temp.id('b1')) -> 'posted') e limit 1) - 'publish_at' - 'approved_at',
  jsonb_build_object('id', pg_temp.id('04'), 'kind', 'feature', 'kind_label', 'Room feature', 'photo_key', 'bath', 'image_url', 'https://example.invalid/4.jpg', 'caption', 'Zz four',
                     'hashtags', '[]'::jsonb, 'status', 'published', 'approved_by_name', 'Olga', 'ig_permalink', 'https://www.instagram.com/p/zz/', 'fb_post_id', null, 'error', null, 'stuck', false),
  'list: the post object');
select is((select e ->> 'error' from jsonb_array_elements(pg_temp.list(pg_temp.id('b1')) -> 'scheduled') e where e ->> 'status' = 'failed'), 'meta_190', 'list: a failed post carries its error');
-- coming_up: the first Monday from today has a post, so the next two Mondays after it, each with its kind
select is(jsonb_array_length(pg_temp.list(pg_temp.id('b1')) -> 'coming_up'), 2, 'list: coming_up holds two weeks');
select is(pg_temp.list(pg_temp.id('b1')) -> 'coming_up',
  pg_temp.coming(),
  'list: coming_up skips the Monday that has a post');
select is(pg_temp.list(pg_temp.id('b2')), '{"ok":false,"reason":"not_authorized"}'::jsonb, 'list: still refused on b2 for the admin');

-- 7. save -------------------------------------------------------------------------------------------------------------------------------------------------------------------------
select is(pg_temp.save(pg_temp.id('01'), '   ', null, null), '{"ok":false,"reason":"bad_caption"}'::jsonb, 'save: a blank caption is refused');
select is(pg_temp.save(pg_temp.id('01'), repeat('x', 2201), null, null), '{"ok":false,"reason":"bad_caption"}'::jsonb, 'save: a caption over 2200 is refused');
select is(pg_temp.save(pg_temp.id('01'), null, array['#ok', 'bad tag'], null), '{"ok":false,"reason":"bad_hashtags"}'::jsonb, 'save: a bad tag is refused');
select is(pg_temp.save(pg_temp.id('01'), null, (select array_agg('#T' || g) from generate_series(1, 13) g), null), '{"ok":false,"reason":"bad_hashtags"}'::jsonb, 'save: 13 tags are refused');
select is(pg_temp.save(pg_temp.id('01'), null, null, now() - interval '1 minute'), '{"ok":false,"reason":"bad_time"}'::jsonb, 'save: a time in the past is refused');
select is(pg_temp.save(pg_temp.id('01'), null, null, now() + interval '14 days 1 minute'), '{"ok":false,"reason":"bad_time"}'::jsonb, 'save: a time past 14 days is refused');
select is(pg_temp.save(pg_temp.id('04'), 'Zz new', null, null), '{"ok":false,"reason":"locked"}'::jsonb, 'save: a published post is locked');
select is(pg_temp.save(pg_temp.id('07'), 'Zz new', null, null), '{"ok":false,"reason":"locked"}'::jsonb, 'save: a post being published is locked');
select is(pg_temp.save(gen_random_uuid(), 'Zz new', null, null), '{"ok":false,"reason":"not_found"}'::jsonb, 'save: a missing post is not_found for an admin');
select is(pg_temp.save(pg_temp.id('01'), '  Zz edited draft  ', array['#GenSan', '#StaycationPH'], now() + interval '4 days') #>> '{post,caption}', 'Zz edited draft',
  'save: a draft takes the edit (caption trimmed)');
select is((select array[status, array_to_string(hashtags, ' ')] from pg_temp.r(pg_temp.id('01'))), array['draft', '#GenSan #StaycationPH'], 'save: the draft stays a draft with its new tags');
select ok((select edited_by = pg_temp.id('a1') and edited_at = now() and publish_at = now() + interval '4 days' from pg_temp.r(pg_temp.id('01'))),
  'save: edited_by, edited_at and the new time are stamped');
-- p2 is approved by the owner: an edit sends it back to draft and clears the approval; the tags and time stay as they were (null = leave as is)
select is(pg_temp.save(pg_temp.id('02'), 'Zz two edited', null, null) - 'post', '{"ok":true,"approval_reset":true}'::jsonb, 'save: editing an approved post says the approval was reset');
select ok((select status = 'draft' and approved_by is null and approved_at is null and hashtags = array['#GenSan'] and publish_at = now() + interval '3 days'
             from pg_temp.r(pg_temp.id('02'))), 'save: the approved post is a draft again, approval cleared, the rest kept');

-- 8. decide -----------------------------------------------------------------------------------------------------------------------------------------------------------------------
select is(pg_temp.decide(pg_temp.id('01'), 'publish'), '{"ok":false,"reason":"bad_action"}'::jsonb, 'decide: an unknown action is refused');
select is(pg_temp.decide(pg_temp.id('01'), 'approve') #>> '{post,status}', 'approved', 'decide: approve turns a draft into approved');
select ok((select approved_by = pg_temp.id('a1') and approved_at = now() and publish_at = now() + interval '4 days' from pg_temp.r(pg_temp.id('01'))),
  'decide: approve stamps approved_by and approved_at and keeps a future time');
select is(pg_temp.decide(pg_temp.id('01'), 'approve'), '{"ok":false,"reason":"bad_state","status":"approved"}'::jsonb, 'decide: approve twice is refused');
select is(pg_temp.decide(pg_temp.id('06'), 'approve') #>> '{post,approved_by_name}', 'Alma', 'decide: the approver name comes back');
select is((select publish_at from pg_temp.r(pg_temp.id('06'))), now() + interval '5 minutes', 'decide: approving a post whose time has passed moves it to now + 5 minutes');
select is(pg_temp.decide(pg_temp.id('06'), 'unapprove') #>> '{post,status}', 'draft', 'decide: unapprove turns approved back into a draft');
select ok((select approved_by is null and approved_at is null from pg_temp.r(pg_temp.id('06'))), 'decide: unapprove clears the approval');
select is(pg_temp.decide(pg_temp.id('06'), 'unapprove'), '{"ok":false,"reason":"bad_state","status":"draft"}'::jsonb, 'decide: a draft cannot be unapproved');
select is(pg_temp.decide(pg_temp.id('06'), 'skip') #>> '{post,status}', 'skipped', 'decide: skip a draft');
select is(pg_temp.decide(pg_temp.id('01'), 'skip') #>> '{post,status}', 'skipped', 'decide: skip an approved post');
select is(pg_temp.decide(pg_temp.id('04'), 'skip'), '{"ok":false,"reason":"bad_state","status":"published"}'::jsonb, 'decide: a published post cannot be skipped');
select is(pg_temp.decide(pg_temp.id('07'), 'skip'), '{"ok":false,"reason":"bad_state","status":"publishing"}'::jsonb, 'decide: a post being published cannot be skipped');
select is(pg_temp.decide(pg_temp.id('02'), 'retry'), '{"ok":false,"reason":"bad_state","status":"draft"}'::jsonb, 'decide: only a failed post can be retried');
-- p3 failed at attempts 3: retry makes it approved, attempts 2 (one more try), error cleared, the approval kept
select is(pg_temp.decide(pg_temp.id('03'), 'retry') #>> '{post,status}', 'approved', 'decide: retry turns failed into approved');
select ok((select attempts = 2 and error is null and approved_by = pg_temp.id('a2') from pg_temp.r(pg_temp.id('03'))),
  'decide: retry leaves one more try, clears the error and keeps the approval');

-- 9. due selector -----------------------------------------------------------------------------------------------------------------------------------------------------------------
-- b1 now: p3 approved, past, attempts 2 (due); p2 draft; p1 and p6 skipped; p7 publishing; this week's post draft. Add d1..d4 approved: d1 past attempts 0, d2 past attempts 3 (spent),
-- d3 in the future, d4 past attempts 1 (older than d1). Due, oldest first, at most 3: p3 (1 day ago), d4 (2 hours ago), d1 (1 hour ago).
reset role;
insert into public.social_posts(id, property_id, week_start, kind, photo_key, image_url, caption, status, publish_at, attempts) values
  (pg_temp.id('d1'), pg_temp.id('b1'), '2031-01-06', 'tip', 'a', 'https://example.invalid/d1.jpg', 'Zz d1', 'approved', now() - interval '1 hour', 0),
  (pg_temp.id('d2'), pg_temp.id('b1'), '2031-01-13', 'tip', 'a', 'https://example.invalid/d2.jpg', 'Zz d2', 'approved', now() - interval '3 days', 3),
  (pg_temp.id('d3'), pg_temp.id('b1'), '2031-01-20', 'tip', 'a', 'https://example.invalid/d3.jpg', 'Zz d3', 'approved', now() + interval '1 hour', 0),
  (pg_temp.id('d4'), pg_temp.id('b1'), '2031-01-27', 'tip', 'a', 'https://example.invalid/d4.jpg', 'Zz d4', 'approved', now() - interval '2 hours', 1),
  (pg_temp.id('d5'), pg_temp.id('b2'), '2031-01-06', 'tip', 'a', 'https://example.invalid/d5.jpg', 'Zz d5', 'approved', now() - interval '9 days', 0);
select pg_temp.as_service();
select is((select array_agg(caption order by n) from (select caption, row_number() over () n from public.social_due_v1(pg_temp.id('b1'))) x), array['Zz three', 'Zz d4', 'Zz d1'],
  'due: approved, due, attempts < 3, oldest first, at most 3, this property only');
select is((select count(*)::integer from public.social_due_v1()), 0, 'due: the default is the house property (no fixture there)');
select pg_temp.as_user(pg_temp.id('a2'));
select is(pg_temp.try(format('select to_jsonb(array(select id from public.social_due_v1(%L)))', pg_temp.id('b1'))), '{"err":"42501"}'::jsonb, 'due: a signed-in owner cannot run it');
reset role;
select ok(has_function_privilege('service_role', 'public.social_due_v1(uuid)', 'execute') and not has_function_privilege('anon', 'public.social_due_v1(uuid)', 'execute'),
  'due: service_role only');

-- 10. helpers, touch trigger, cron helper ------------------------------------------------------------------------------------------------------------------------------------
-- ISO weeks: 2030-03-04 is W10 (10 % 3 = 1 feature), 2030-03-11 W11 (2 guest_love), 2030-03-18 W12 (0 tip), 2026-12-28 W53 (2 guest_love)
select is(array[public.social_kind_v1('2030-03-04'), public.social_kind_v1('2030-03-11'), public.social_kind_v1('2030-03-18'), public.social_kind_v1('2026-12-28')],
  array['feature', 'guest_love', 'tip', 'guest_love'], 'kind: ISO week % 3 = 0 tip, 1 feature, 2 guest_love');
select is(array[public.social_kind_label_v1('tip'), public.social_kind_label_v1('feature'), public.social_kind_label_v1('guest_love')], array['Stay tip', 'Room feature', 'Guest love'],
  'kind: the three labels');
update public.social_posts set updated_at = '2000-01-01' where id = pg_temp.id('d1');
select is((select updated_at from public.social_posts where id = pg_temp.id('d1')), now(), 'touch: every update stamps updated_at');
select is(public.social_cron_v1('telegram-cassy'), false, 'cron: only social-draft and social-publish are ever called');
select is(public.social_cron_v1('social-publish'), false, 'cron: no house property here (or no secret), so nothing is sent and nothing raises');
select ok(not has_function_privilege('service_role', 'public.social_cron_v1(text)', 'execute') and not has_function_privilege('authenticated', 'public.social_cron_v1(text)', 'execute'),
  'cron: the helper is closed to the API roles');

-- 11. a post left in publishing: refused while fresh, freed by retry after 15 minutes (p7 was put in publishing 10 minutes ago at insert; updated_at is now())
select pg_temp.as_user(pg_temp.id('a1'));
select is(pg_temp.decide(pg_temp.id('07'), 'retry'), '{"ok":false,"reason":"bad_state","status":"publishing"}'::jsonb, 'stuck: a post being published right now cannot be retried');
reset role;
alter table public.social_posts disable trigger s_social_posts_touch;
update public.social_posts set updated_at = now() - interval '20 minutes' where id = pg_temp.id('07');
alter table public.social_posts enable trigger s_social_posts_touch;
select pg_temp.as_user(pg_temp.id('a1'));
select is((pg_temp.list(pg_temp.id('b1')) -> 'scheduled') @> '[{"status":"publishing","stuck":true}]'::jsonb, true, 'stuck: the list marks a post left in publishing for over 15 minutes');
select is(pg_temp.decide(pg_temp.id('07'), 'retry') #>> '{post,status}', 'approved', 'stuck: retry frees it for the next run');
reset role;

select * from finish();
rollback;
