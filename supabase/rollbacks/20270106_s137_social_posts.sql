-- Rollback of s137_social_posts_20270106 (migration 20270106000000_s137_social_posts.sql).
-- Unschedules the two social jobs, drops the s137 functions, the five restrictive app_settings policies of the social key, the social setting row and the social_posts table.
-- DATA LOSS by design: every social post row (drafts, approvals, the Instagram and Facebook ids) and the social setting (publish_live and the cached ig_user_id).
-- Posts already on Instagram and the Facebook Page stay there.
-- Roll the Staff app Posts screen and the social-draft and social-publish edge functions back first: they call these functions and read social_posts.
begin;

do $cron$
declare j text;
begin
  if to_regclass('cron.job') is null then return; end if;
  foreach j in array array['social-draft-mon-0900', 'social-publish-15m'] loop
    if exists (select 1 from cron.job where jobname = j) then perform cron.unschedule(j); end if;
  end loop;
end $cron$;

drop function if exists public.social_posts_list_v1(uuid);
drop function if exists public.social_post_save_v1(uuid, text, text[], timestamptz);
drop function if exists public.social_post_decide_v1(uuid, text);
drop function if exists public.social_due_v1(uuid);
drop function if exists public.social_cron_v1(text);
drop function if exists public.social_kind_label_v1(text);
drop function if exists public.social_kind_v1(date);
drop function if exists public.social_post_json_v1(public.social_posts);

drop policy if exists app_settings_social_closed_anon on public.app_settings;
drop policy if exists app_settings_social_closed_sel on public.app_settings;
drop policy if exists app_settings_social_closed_ins on public.app_settings;
drop policy if exists app_settings_social_closed_upd on public.app_settings;
drop policy if exists app_settings_social_closed_del on public.app_settings;
delete from public.app_settings where key = 'social';

drop table if exists public.social_posts;
drop function if exists public.s_social_posts_touch_v1();

-- post-check: nothing the release added is left
do $c$
declare v_left boolean;
begin
  if to_regclass('public.social_posts') is not null then raise exception 'rollback s137: social_posts is still there' using errcode = '55000'; end if;
  if exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public'
              and p.proname in ('social_posts_list_v1', 'social_post_save_v1', 'social_post_decide_v1', 'social_due_v1', 'social_cron_v1', 'social_kind_label_v1', 'social_kind_v1',
                                'social_post_json_v1', 's_social_posts_touch_v1')) then
    raise exception 'rollback s137: a function of the release is still there' using errcode = '55000'; end if;
  if exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'app_settings' and policyname like 'app_settings_social_closed_%') then
    raise exception 'rollback s137: a social app_settings policy is still there' using errcode = '55000'; end if;
  if exists (select 1 from public.app_settings where key = 'social') then raise exception 'rollback s137: the social setting is still there' using errcode = '55000'; end if;
  if to_regclass('cron.job') is not null then
    execute $q$select exists (select 1 from cron.job where jobname in ('social-draft-mon-0900', 'social-publish-15m'))$q$ into v_left;
    if v_left then raise exception 'rollback s137: a social cron job is still scheduled' using errcode = '55000'; end if;
  end if;
end $c$;

commit;
