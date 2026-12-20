-- 20270126000000_hazard_alerts.sql
-- Weather cohesion lane L2 (PLAN-weather-cohesion-2026-12-20 section 4.2, D-484): the store for official hazard warnings (PAGASA, USGS, GDACS) that the
-- hazard-ingest function (lane L3) will write, and the per-source health row that weather-proxy v8 (lane L4) reads for hub.stale_sources. NOT APPLIED.
-- Rollback: supabase/rollbacks/20270126_hazard_alerts.sql. Release: supabase/releases/hazard_alerts_20270126.release.json. Test: supabase/tests/database/hazard_alerts.sql.
--
-- Columns follow the Bantay AlertRow (alerts-ingest/parse.ts:5) and safety_alerts (Bantay 0007), less the family-only columns (checklist, timeline, previous_bulletin),
-- plus distance_km (km from the unit pin, null = area-wide) and notified_ref (the last ref a staff notice was written for, lane L3b: a new level is a new ref).
-- Unknown is null, never 0 (lat, lon, level, distance_km).
--
-- Access: row level security on, no policy, every grant removed from anon and authenticated. Only service_role (bypasses RLS) reads and writes:
-- hazard-ingest writes, weather-proxy reads and returns a filtered list. No front end reads these tables directly.
-- Idempotent: create ... if not exists, and the grants state the end state. The runner wraps the file (no begin/commit here).

create table if not exists public.hazard_alerts (
  id text primary key,
  kind text not null check (kind in ('tcws', 'rainfall', 'thunderstorm', 'heat', 'flood', 'advisory', 'quake', 'tsunami', 'volcano', 'gdacs')),
  level text,
  title text not null,
  what text not null,
  where_text text not null,
  when_text text not null,
  do_now text not null,
  source text not null,
  source_url text,
  issued_at timestamptz not null,
  lat double precision check (lat between -90 and 90),
  lon double precision check (lon between -180 and 180),
  distance_km double precision check (distance_km >= 0),
  bulletin text not null,
  expires_at timestamptz,
  stale boolean not null default false,
  fetched_at timestamptz not null default now(),
  notified_ref text
);
create index if not exists hazard_alerts_expires_at on public.hazard_alerts (expires_at);
create index if not exists hazard_alerts_source on public.hazard_alerts (source);

create table if not exists public.hazard_sources (
  source text primary key,
  last_ok_at timestamptz,
  last_error_at timestamptz,
  last_error text check (char_length(last_error) <= 500),
  checked_at timestamptz not null default now()
);

alter table public.hazard_alerts enable row level security;
alter table public.hazard_sources enable row level security;
revoke all on public.hazard_alerts, public.hazard_sources from public, anon, authenticated;
grant select, insert, update, delete on public.hazard_alerts, public.hazard_sources to service_role;
