-- unit_history_20270304: the history behind the Unit tab of the Staff app (temperature, who was here, electricity, rules, device health).
-- DRAFT. NOT APPLIED. No begin/commit: the apply runner wraps the file and the ledger row in one transaction.
-- Rollback: supabase/rollbacks/20270304_unit_history.sql. Test: supabase/tests/database/unit_history.sql.
--   unit_history               hourly values, daily sums and events. No name, code or who. Kept 90 days.
--   unit_history_put_v1(json)  the learning job on the HA server, with the same x-unit-key as unit_sync_v1. Replaces one time window.
--   unit_history_v1()          signed-in owner and admin only. Doors and lock come from door_sensor_lines and door_lock_records.

do $g$ begin
  if to_regprocedure('public.unit_caller_v1()') is null or to_regclass('public.door_sensor_lines') is null
     or to_regclass('public.door_lock_records') is null or to_regclass('public.door_lock_status') is null or to_regclass('public.utility_rates') is null then
    raise exception 'unit_history needs unit_status (20270210000000), door_app_r2 (20270216000000) and utility_rates' using errcode = '55000';
  end if;
end $g$;

create table if not exists public.unit_history (
  property_id uuid not null references public.properties(id) on delete cascade,
  kind text not null check (kind in ('hour', 'fc', 'bed', 'k10', 'day', 'ac', 'kit', 'tv', 'rule', 'restart', 'health')),
  at timestamptz not null,
  data jsonb not null check (jsonb_typeof(data) = 'object' and octet_length(data::text) <= 2000),
  primary key (property_id, kind, at));
alter table public.unit_history enable row level security;
revoke all on public.unit_history from public, anon, authenticated, service_role;

create or replace function public.unit_history_put_v1(p jsonb)
returns jsonb language plpgsql volatile security definer set search_path = '' as $$
declare v_pid uuid; v_from timestamptz; v_to timestamptz; v_n integer;
        v_key text := nullif(current_setting('request.headers', true), '')::jsonb->>'x-unit-key';
begin
  if v_key is null or char_length(v_key) not between 40 and 200 then raise exception 'not_authorized' using errcode = '42501'; end if;
  select l.property_id into v_pid from public.unit_link l where l.key_sha256 = encode(sha256(convert_to(v_key, 'UTF8')), 'hex');
  if v_pid is null then raise exception 'not_authorized' using errcode = '42501'; end if;
  if p is null or jsonb_typeof(p) <> 'object' or octet_length(p::text) > 200000 or coalesce(jsonb_typeof(p->'rows'), '') <> 'array'
     or coalesce(jsonb_typeof(p->'from'), '') <> 'number' or coalesce(jsonb_typeof(p->'to'), '') <> 'number'
     or (p->>'to')::numeric <= (p->>'from')::numeric or (p->>'to')::numeric - (p->>'from')::numeric > 9 * 86400 then
    raise exception 'bad_history' using errcode = '22023';
  end if;
  v_from := to_timestamp((p->>'from')::numeric); v_to := to_timestamp((p->>'to')::numeric);
  delete from public.unit_history h where h.property_id = v_pid and (h.at >= v_from and h.at < v_to or h.at < now() - interval '90 days');
  insert into public.unit_history (property_id, kind, at, data)
  select distinct on (r->>0, to_timestamp((r->>1)::numeric)) v_pid, r->>0, to_timestamp((r->>1)::numeric), r->2
    from jsonb_array_elements(p->'rows') r
   where to_timestamp((r->>1)::numeric) >= greatest(v_from, now() - interval '90 days') and to_timestamp((r->>1)::numeric) < v_to;
  get diagnostics v_n = row_count;
  return jsonb_build_object('ok', true, 'rows', v_n);
end $$;

create or replace function public.unit_history_v1()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare c record; v_now timestamptz := now(); v_day timestamptz; v_out jsonb;
begin
  select * into c from public.unit_caller_v1();
  if c.role is null or c.role not in ('owner', 'admin') then return jsonb_build_object('ok', false, 'reason', 'not_authorized'); end if;
  if c.property_id is null or not exists (select 1 from public.unit_history h where h.property_id = c.property_id) then
    return jsonb_build_object('ok', true, 'role', c.role, 'empty', true);
  end if;
  v_day := date_trunc('day', v_now at time zone 'Asia/Manila') at time zone 'Asia/Manila';
  with h as (select x.kind, x.at, extract(epoch from x.at)::bigint t, x.data d from public.unit_history x
              where x.property_id = c.property_id and x.at >= v_day - interval '13 days')
  select jsonb_build_object('ok', true, 'role', c.role, 'now', extract(epoch from v_now)::bigint,
    'at', (select max(t) from h where kind in ('bed', 'k10') and at <= v_now),
    'rate', (select r.php_per_kwh from public.utility_rates r where r.provider = 'socoteco2' and r.effective_from <= (v_now at time zone 'Asia/Manila')::date order by r.effective_from desc limit 1),
    'bed', coalesce((select jsonb_agg(jsonb_build_array(t, d->'t', d->'h') order by at) from h where kind = 'bed' and at > v_now - interval '24 hours'), '[]'),
    'k10', coalesce((select jsonb_agg(jsonb_build_array(t, d->'t') order by at) from h where kind = 'k10' and at > v_now - interval '24 hours'), '[]'),
    'hours', coalesce((select jsonb_agg(jsonb_build_array(t, d->'bed', d->'bh', d->'kit', d->'out', d->'pm', d->'fw', d->'v') order by at) from h where kind = 'hour' and at > v_now - interval '7 days'), '[]'),
    'fc', coalesce((select jsonb_agg(jsonb_build_array(t, d->'t') order by at) from h where kind = 'fc' and at > v_now - interval '1 hour' and at < v_now + interval '7 days'), '[]'),
    'days', coalesce((select jsonb_agg(jsonb_build_object('t', t, 'p', d->'p', 'ac', d->'ac', 'run', d->'run') order by at) from h where kind = 'day'), '[]'),
    'ac', coalesce((select jsonb_agg(jsonb_build_array(t, d->'e') order by at) from h where kind = 'ac' and at > v_now - interval '8 days'), '[]'),
    'kit', coalesce((select jsonb_agg(jsonb_build_array(t, d->'e') order by at) from h where kind = 'kit' and at > v_now - interval '3 days'), '[]'),
    'tv', coalesce((select jsonb_agg(jsonb_build_array(t, d->'e') order by at) from h where kind = 'tv' and at > v_now - interval '3 days'), '[]'),
    'doors', coalesce((select jsonb_agg(jsonb_build_array(extract(epoch from s.at)::bigint, s.door, s.action) order by s.at) from public.door_sensor_lines s
              where s.property_id = c.property_id and s.at > v_now - interval '7 days'), '[]'),
    'lock', coalesce((select jsonb_agg(jsonb_build_array(extract(epoch from l.at)::bigint, l.action, l.method) order by l.at) from public.door_lock_records l
              where l.property_id = c.property_id and l.at > v_now - interval '48 hours'), '[]'),
    'rules', coalesce((select jsonb_agg(jsonb_build_array(q.t, q.d->'cmd', q.d->'why', q.d->'d') order by q.t desc) from (select t, d from h where kind = 'rule' order by at desc limit 20) q), '[]'),
    'restart', coalesce((select jsonb_agg(t order by at) from h where kind = 'restart' and at > v_now - interval '7 days'), '[]'),
    'health', coalesce((select d->'d' from h where kind = 'health' order by at desc limit 1), '[]'::jsonb)
              || coalesce((select jsonb_build_array(jsonb_build_array('Door lock', extract(epoch from k.entry_read_at)::bigint, k.battery))
                    from public.door_lock_status k where k.property_id = c.property_id), '[]'::jsonb))
  into v_out;
  return v_out;
end $$;

revoke all on function public.unit_history_put_v1(jsonb), public.unit_history_v1() from public, anon, authenticated, service_role;
grant execute on function public.unit_history_put_v1(jsonb) to anon; -- HA has the public API key and its own secret key
grant execute on function public.unit_history_v1() to authenticated;
