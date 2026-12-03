-- 20270101000000_guide_name.sql
-- Guest guide: sign in by NAME (D-471, owner 2026-12-04; contract docs/name-signin-20261204/contracts.md sections 0, 1, 2, 6 and amendment A1).
-- NOT APPLIED. Release id guide_name_20270101, phase expand, contract supabase/releases/guide_name_20270101.release.json,
-- rollback supabase/rollbacks/20270101_guide_name.sql, pgTAP supabase/tests/database/guide_name.sql.
-- No begin/commit here (the apply runner wraps the file with the ledger row). No delete, drop, truncate or rename of data in this file (expand phase):
-- retention is done by UPDATE (scrub) and by the existing guide_sweep_v1().
--
-- WHAT IT ADDS
--   table  guide_name_signins          one row per name a phone typed (status matched / pending / approved / blocked / ended). RLS on, no policy, no grant to any client role.
--   cols   guide_sessions.via, guide_sessions.name_signin_id   (null = date or code sign-in: guide_session_v1 and guide_code_v1 are NOT replaced)
--   key    app_settings guide_name_mode   on (default) | approve_all | off   (read only by the server)
--   guest  guide_name_v1(name, device), guide_name_check_v1(pass, need)                                 anon + authenticated
--   staff  staff_guide_names_v1, staff_guide_name_decide_v1, staff_guide_name_mode_v1             authenticated, owner or admin (manage_guest_inbox)
--   trig   guide_name_signins_push_trg  (kind guide_name to notify-staff-inbox; until that function is deployed it answers bad_kind and nothing is sent)
--   REPLACED (same signatures, md5 guards below, V8 = 20261206000000 is the newest source of all three; no later migration touches them):
--          guide_token_thread_v1  (a session with via set is live only while its sign-in row is matched or approved, the stay is still confirmed with the same check-in
--                                  date, and Manila today is on or after check-in minus 3), guide_thread_v1 and guide_send_v1 (a via session answers reason 'session').
--   internal (postgres only): guide_name_words_v1, guide_name_sound_v1, guide_name_edit1_v1 (contract) and, added by this lane, guide_name_filler_v1, guide_name_rate_v1,
--          guide_name_chain_v1, guide_name_classify_v1, guide_name_keys_v1, guide_name_mint_v1, guide_name_mode_v1.
--   fuzzystrmatch is NOT used: nothing here depends on an extension whose live state is unknown.
--
-- ORCHESTRATOR MUST VERIFY BEFORE APPLYING (nothing live could be read here): the live md5(replace(prosrc, chr(13), '')) of guide_token_thread_v1, guide_thread_v1 and
-- guide_send_v1 equals the three values in the guard of section 1 (they are the md5 of the V8 bodies, from the migration source; a hotfix applied by hand would differ and
-- the guard then refuses with 55000). Also check that guide_sweep_v1, guide_client_addr_v1, guest_name_key, stay_uid_inquiry_v1 and stay_same_guest_v1 exist live.
--
-- RULES THIS FILE FOLLOWS
--   * A name opens Wi-Fi, house phone and door guide only on a CLEAR match. Clear = every typed word equals a word of ONE name on the stay (exact, joined or sound-alike form)
--     AND at least one typed word is the FIRST word of that name or a joined form. Surname alone, a middle word alone, a wrong second word, a one-edit slip, a prefix, initials
--     and the nickname list are NEAR: a pending row, the 24 hour pass and the alert, with the booking already picked.
--   * A1: a filler word (guest, test, admin, ...) is level none: pending row + alert, never matches a stay and never becomes a name source after Approve (Approve works for that row only).
--     Still no row and no alert: under 2 letters, a name past the per-device or per-address caps, past a fuse, and mode off.
--   * Caps run BEFORE any match, hits included. No shared cap ever stops a clear match: two fuses limit only storage and alerts.
--   * Nothing the guest types is trusted: names are cut to 40 letters, compared by fixed SQL rules (no model), and the answers carry the booking's first name, never the typed text.
--   * guide_auth_attempts keys of this release (md5 pseudonyms, kept 2 to 3 days, same note as the guide code release): gna:<addr>:<nh>:<r>, gnd:<dev>:<nh>:<r>, gnc:<addr>.
--     r = h hit, n near, m miss. gnc is one row per call, written only while the address is under 30 calls in 15 minutes (the "30 calls in 15 minutes" rule).


-- 0. guards -----------------------------------------------------------------------------------------------------------------------------------------------------------------------
do $$
begin
  if to_regclass('public.guide_name_signins') is not null then
    raise exception 'guide_name: already applied (public.guide_name_signins exists)' using errcode = '55000'; end if;
  if to_regclass('public.guide_sessions') is null or to_regclass('public.guide_threads') is null or to_regclass('public.guide_auth_attempts') is null
     or to_regclass('public.calendar_events') is null or to_regclass('public.airbnb_reservations') is null or to_regclass('public.booking_inquiries') is null
     or to_regclass('public.guests') is null or to_regclass('public.guest_profile_details') is null or to_regclass('public.guest_companions') is null
     or to_regclass('public.app_settings') is null or to_regclass('public.admin_audit_log') is null then
    raise exception 'guide_name: a table this release reads is missing' using errcode = '55000'; end if;
  if to_regprocedure('public.guest_name_key(text)') is null or to_regprocedure('public.stay_uid_inquiry_v1(text)') is null
     or to_regprocedure('public.stay_same_guest_v1(uuid,uuid)') is null or to_regprocedure('public.guide_client_addr_v1()') is null
     or to_regprocedure('public.guide_sweep_v1()') is null or to_regprocedure('public.current_staff_authorized(text,uuid)') is null
     or to_regprocedure('public.guide_secrets_v1(text)') is null or to_regprocedure('public.guide_code_v1(text,text)') is null
     or to_regprocedure('extensions.gen_random_bytes(integer)') is null or to_regprocedure('extensions.digest(text,text)') is null then
    raise exception 'guide_name: a function this release calls is missing' using errcode = '55000'; end if;
end $$;

-- 1. md5 guards on the three bodies this file replaces. The values are the md5 of the V8 bodies (20261206000000_guide_v8_messages_analytics.sql lines 161, 307 and 325),
--    md5 of the text between the dollar quotes with CR removed, the same way the guards of 20261231000000_guide_code.sql work.
do $$
declare v_t text; v_th text; v_sd text;
begin
  select md5(replace(p.prosrc, E'\r', '')) into v_t from pg_proc p where p.oid = to_regprocedure('public.guide_token_thread_v1(text)');
  if v_t is distinct from '5063f00acd607e441bb16c6202e6cc07' then
    raise exception 'guide_name: public.guide_token_thread_v1 is not the body this release was cut from (md5 %)', v_t using errcode = '55000'; end if;
  select md5(replace(p.prosrc, E'\r', '')) into v_th from pg_proc p where p.oid = to_regprocedure('public.guide_thread_v1(text,timestamptz)');
  if v_th is distinct from '55fff46c973a50f597008e4b17c0ce1a' then
    raise exception 'guide_name: public.guide_thread_v1 is not the body this release was cut from (md5 %)', v_th using errcode = '55000'; end if;
  select md5(replace(p.prosrc, E'\r', '')) into v_sd from pg_proc p where p.oid = to_regprocedure('public.guide_send_v1(text,text,text)');
  if v_sd is distinct from 'c65e132e7346a1a3e8896889c47fecd7' then
    raise exception 'guide_name: public.guide_send_v1 is not the body this release was cut from (md5 %)', v_sd using errcode = '55000'; end if;
end $$;

-- 2. table and columns ------------------------------------------------------------------------------------------------------------------------------------------------------------
create table public.guide_name_signins (
  id                uuid primary key default gen_random_uuid(),
  property_id       uuid not null,
  status            text not null check (status in ('matched', 'pending', 'approved', 'blocked', 'ended')),
  level             text not null check (level in ('clear', 'near', 'none', 'two', 'held')),
  typed_name        text check (typed_name is null or (char_length(typed_name) <= 40
                       and typed_name !~ '[^A-Za-z\u00C0-\u024F\u0370-\u03FF\u0400-\u052F\u0530-\u058F\u0590-\u08FF\u0900-\u0DFF\u0E00-\u0EFF\u1000-\u109F\u10A0-\u10FF\u1100-\u11FF\u1780-\u17FF\u1E00-\u1EFF\u3040-\u30FF\u3400-\u4DBF\u4E00-\u9FFF\uAC00-\uD7AF\uFF21-\uFF3A\uFF41-\uFF5A ]'
                       and typed_name !~ '[\u00D7\u00F7\u0375\u037E\u0384-\u0385\u0387\u03F6\u0482\u0488-\u0489\u055A-\u055F\u0589-\u058F\u05BE\u05C0\u05C3\u05C6\u05F3-\u060F\u061B-\u061F\u0660-\u066D\u06D4\u06DD-\u06DE\u06E9\u06F0-\u06F9\u06FD-\u06FE\u0700-\u070F\u07C0-\u07C9\u07F6-\u07F9\u07FE-\u07FF\u0830-\u083E\u085E\u0888\u0890-\u0891\u08E2\u0964-\u0970\u09E6-\u09EF\u09F2-\u09FB\u09FD\u0A66-\u0A6F\u0A76\u0AE6-\u0AF1\u0B66-\u0B70\u0B72-\u0B77\u0BE6-\u0BFA\u0C66-\u0C7F\u0C84\u0CE6-\u0CEF\u0D4F\u0D58-\u0D5E\u0D66-\u0D79\u0DE6-\u0DEF\u0DF4\u0E3F\u0E4F-\u0E5B\u0ED0-\u0ED9\u1040-\u104F\u1090-\u1099\u109E-\u109F\u10FB\u115F-\u1160\u17B4-\u17B5\u17D4-\u17D6\u17D8-\u17DB\u17E0-\u17F9\u309B-\u309C\u30A0\u30FB]')),
  name_key          text check (name_key is null or char_length(name_key) <= 40),
  calendar_event_id uuid,                                  -- first stay of the chain; no foreign key
  stay_checkin      date,                                  -- check-in of that stay (the liveness rule compares it with the stay's current check-in)
  stay_checkout     date,                                  -- check-out of the end of the chain
  pass_hash         text not null unique check (pass_hash ~ '^[a-f0-9]{64}$'),
  device_hash       text,
  addr_key          text,
  first_seen_at     timestamptz not null default now(),
  last_seen_at      timestamptz,
  checks_day        date,
  checks_n          int not null default 0,
  decided_at        timestamptz,
  decided_by        uuid references auth.users(id) on delete set null,
  block_until       timestamptz,
  scrubbed_at       timestamptz
);
create index guide_name_signins_status_idx on public.guide_name_signins(status, first_seen_at);
create index guide_name_signins_addr_idx on public.guide_name_signins(addr_key, name_key);
create index guide_name_signins_device_idx on public.guide_name_signins(device_hash);
create index guide_name_signins_event_idx on public.guide_name_signins(calendar_event_id);
alter table public.guide_name_signins enable row level security;
revoke all on public.guide_name_signins from public, anon, authenticated, service_role;
-- no policies and no grants: only the SECURITY DEFINER functions below (they run as the owner) touch this table.

alter table public.guide_sessions
  add column via text check (via in ('name', 'approved')),
  add column name_signin_id uuid references public.guide_name_signins(id) on delete cascade;
alter table public.guide_sessions
  add constraint guide_sessions_via_chk check ((via is null) = (name_signin_id is null));
create index guide_sessions_name_signin_idx on public.guide_sessions(name_signin_id) where name_signin_id is not null;

insert into public.app_settings(key, value) values ('guide_name_mode', '"on"'::jsonb) on conflict (key) do nothing;

-- guide_name_mode is read and written only by the server (the "anon select public" policy of 20260701193740 is a deny list, and app_settings_admin_write lets manage_staff write any key):
-- restrictive policies close the key to anon and to every signed-in role, the pattern of booking_policy in 20261227000000 lines 148-159. The definer functions run as the owner and are not affected;
-- the mode changes only through staff_guide_name_mode_v1, which writes an audit row.
drop policy if exists app_settings_guide_name_mode_closed_anon on public.app_settings;
create policy app_settings_guide_name_mode_closed_anon on public.app_settings as restrictive for select to anon using (key <> 'guide_name_mode');
drop policy if exists app_settings_guide_name_mode_closed_sel on public.app_settings;
create policy app_settings_guide_name_mode_closed_sel on public.app_settings as restrictive for select to authenticated using (key <> 'guide_name_mode');
drop policy if exists app_settings_guide_name_mode_closed_ins on public.app_settings;
create policy app_settings_guide_name_mode_closed_ins on public.app_settings as restrictive for insert to authenticated with check (key <> 'guide_name_mode');
drop policy if exists app_settings_guide_name_mode_closed_upd on public.app_settings;
create policy app_settings_guide_name_mode_closed_upd on public.app_settings as restrictive for update to authenticated using (key <> 'guide_name_mode') with check (key <> 'guide_name_mode');
drop policy if exists app_settings_guide_name_mode_closed_del on public.app_settings;
create policy app_settings_guide_name_mode_closed_del on public.app_settings as restrictive for delete to authenticated using (key <> 'guide_name_mode');

-- 3. internal helpers (postgres only) -------------------------------------------------------------------------------------------------------------------------------------------

-- the Latin letters of Latin-1 and Latin Extended-A/B folded to a-z, lower or upper case (A6.2: "Kovač" = "Kovac", "Łukasz" = "Lukasz", "Straße" = "Strasse"); a letter this does not know stays as it is.
-- Both sides of every comparison go through it (guide_name_words_v1), and guide_name_v1 counts what it leaves as another script.
create function public.guide_name_fold_v1(p_text text) returns text
language sql immutable set search_path = '' as $fn$
  select translate(
    replace(replace(replace(replace(replace(replace(replace(replace(replace(coalesce(p_text, ''),
      U&'\00DF', 'ss'), U&'\00E6', 'ae'), U&'\00C6', 'ae'), U&'\0153', 'oe'), U&'\0152', 'oe'), U&'\00FE', 'th'), U&'\00DE', 'th'), U&'\0133', 'ij'), U&'\0132', 'ij'),
    U&'\00C0\00C1\00C2\00C3\00C4\00C5\00C7\00C8\00C9\00CA\00CB\00CC\00CD\00CE\00CF\00D0\00D1\00D2\00D3\00D4\00D5\00D6\00D8\00D9\00DA\00DB\00DC\00DD\00E0\00E1\00E2\00E3\00E4\00E5\00E7\00E8\00E9\00EA\00EB\00EC\00ED\00EE\00EF\00F0\00F1\00F2\00F3\00F4\00F5\00F6\00F8\00F9\00FA\00FB\00FC\00FD\00FF\0100\0101\0102\0103\0104\0105\0106\0107\0108\0109\010A\010B\010C\010D\010E\010F\0110\0111\0112\0113\0114\0115\0116\0117\0118\0119\011A\011B\011C\011D\011E\011F\0120\0121\0122\0123\0124\0125\0126\0127\0128\0129\012A\012B\012C\012D\012E\012F\0130\0131\0134\0135\0136\0137\0138\0139\013A\013B\013C\013D\013E\0141\0142\0143\0144\0145\0146\0147\0148\0149\014A\014B\014C\014D\014E\014F\0150\0151\0154\0155\0156\0157\0158\0159\015A\015B\015C\015D\015E\015F\0160\0161\0162\0163\0164\0165\0166\0167\0168\0169\016A\016B\016C\016D\016E\016F\0170\0171\0172\0173\0174\0175\0176\0177\0178\0179\017A\017B\017C\017D\017E\0180\0181\0187\0188\018A\018B\018C\0192\0197\0198\0199\019A\01A0\01A1\01A4\01A5\01AC\01AD\01AF\01B0\01B3\01B4\01B5\01B6\01CD\01CE\01CF\01D0\01D1\01D2\01D3\01D4\01D5\01D6\01D7\01D8\01D9\01DA\01DB\01DC\01DE\01DF\01E0\01E1\01E4\01E5\01E6\01E7\01E8\01E9\01EA\01EB\01EC\01ED\01F0\01F4\01F5\01F8\01F9\01FA\01FB\0200\0201\0202\0203\0204\0205\0206\0207\0208\0209\020A\020B\020C\020D\020E\020F\0210\0211\0212\0213\0214\0215\0216\0217\0218\0219\021A\021B\021E\021F\0226\0227\0228\0229\022A\022B\022C\022D\022E\022F\0230\0231\0232\0233\0237\023B\023C\0246\0247\0248\0249\024C\024D\024E\024F',
    'aaaaaaceeeeiiiidnoooooouuuuyaaaaaaceeeeiiiidnoooooouuuuyyaaaaaaccccccccddddeeeeeeeeeegggggggghhhhiiiiiiiiiijjkkkllllllllnnnnnnnnnoooooorrrrrrssssssssttttttuuuuuuuuuuuuwwyyyzzzzzzbbccdddfikklooppttuuyyzzaaiioouuuuuuuuuuaaaaggggkkoooojggnnaaaaaaeeeeiiiioooorrrruuuusstthhaaeeooooooooyyjcceejjrryy');
$fn$;

-- the cleaned words of a name, both sides: lower case, accents folded (guest_name_key), hyphen = space, everything but a-z and space dropped (dots, commas,
-- apostrophes, digits; "SURNAME, GIVEN" first read as "GIVEN SURNAME"; a suffix after a comma (md cpa phd esq dds rn jr sr ii iii iv) dropped), titles (mr mrs ms dr engr atty) and suffixes (jr sr ii iii iv) dropped,
-- a first word "ma" becomes "maria", cut to 40 characters after that.
create function public.guide_name_words_v1(p_text text) returns text[]
language plpgsql immutable set search_path = '' as $fn$
declare v_k text; v_out text[] := '{}'; w text; v_t text := left(coalesce(p_text, ''), 200);
begin
  -- a suffix after a comma ("Santos, Juan, Jr", "Juan Santos, MD") is dropped before the comma form is read (A4)
  v_t := regexp_replace(v_t, '(\s*,\s*(md|cpa|phd|esq|dds|rn|jr|sr|ii|iii|iv)\.?\s*)+$', '', 'i');
  -- "SURNAME, GIVEN" (one comma, text on both sides) is read as "GIVEN SURNAME"; a surname alone then stays near
  if v_t ~ '^[^,]*[^,[:space:]][^,]*,[^,]*[^,[:space:]][^,]*$' then
    v_t := btrim(split_part(v_t, ',', 2)) || ' ' || btrim(split_part(v_t, ',', 1)); end if;
  v_k := public.guide_name_fold_v1(public.guest_name_key(v_t));
  v_k := translate(v_k, '-', ' ');
  v_k := regexp_replace(v_k, '[^a-z ]', '', 'g');
  v_k := btrim(left(btrim(regexp_replace(v_k, '\s+', ' ', 'g')), 40));
  foreach w in array string_to_array(v_k, ' ') loop
    if w = '' or w = any (array['mr', 'mrs', 'ms', 'dr', 'engr', 'atty', 'jr', 'sr', 'ii', 'iii', 'iv']) then continue; end if;
    v_out := v_out || w;
  end loop;
  if cardinality(v_out) > 0 and v_out[1] = 'ma' then v_out[1] := 'maria'; end if;
  -- every key is cut to 40 characters after the last expansion (A4.3): "ma" becoming "maria" must not grow it past the column limit, and both sides are cut the same way
  return array_remove(string_to_array(left(array_to_string(v_out, ' '), 40), ' '), '');
end;
$fn$;

-- the sound-alike form of one cleaned word, used only to compare: ph = f; an h is dropped after a consonant (Jhon, Christine), before a consonant (John) and at the end of a word (Sarah), and kept
-- as the first letter and between two vowels (Johan stays apart from Joan); c and q = k, z = s, y = i, doubled letters single.
create function public.guide_name_sound_v1(p_word text) returns text
language plpgsql immutable set search_path = '' as $fn$
declare w text := lower(coalesce(p_word, ''));
begin
  w := replace(w, 'ph', 'f');
  w := regexp_replace(w, '(?<=[^aeiou])h|(?<=.)h(?=[^aeiou]|$)', '', 'g');
  w := translate(w, 'cqzy', 'kksi');
  return regexp_replace(w, '(.)\1+', '\1', 'g');
end;
$fn$;

-- true when a and b differ by exactly one substitution, insertion, deletion or swap of two neighbours (plain plpgsql, no extension)
create function public.guide_name_edit1_v1(a text, b text) returns boolean
language plpgsql immutable set search_path = '' as $fn$
declare la int := coalesce(char_length(a), 0); lb int := coalesce(char_length(b), 0); i int := 0;
begin
  if a is null or b is null or a = b or abs(la - lb) > 1 then return false; end if;
  while i < least(la, lb) and substr(a, i + 1, 1) = substr(b, i + 1, 1) loop i := i + 1; end loop;
  if la = lb then
    if substr(a, i + 2) = substr(b, i + 2) then return true; end if;
    return substr(a, i + 1, 1) = substr(b, i + 2, 1) and substr(a, i + 2, 1) = substr(b, i + 1, 1) and substr(a, i + 3) = substr(b, i + 3);
  elsif la = lb + 1 then
    return substr(a, i + 2) = substr(b, i + 1);
  else
    return substr(b, i + 2) = substr(a, i + 1);
  end if;
end;
$fn$;

-- true when the name has words and every word is a filler word (amendment A1: such a name is level none, never a match, never a name source)
create function public.guide_name_filler_v1(p_words text[]) returns boolean
language sql immutable set search_path = '' as $fn$
  select cardinality(p_words) > 0 and not exists (
    select 1 from unnest(p_words) w
     where w <> all (array['reserved', 'airbnb', 'not', 'guest', 'user', 'traveler', 'traveller', 'visitor', 'test', 'admin']));
$fn$;

-- 2 = clear, 1 = near, 0 = none, of ONE typed text against ONE name (both cleaned here)
create function public.guide_name_rate_v1(p_typed text, p_name text) returns int
language plpgsql immutable set search_path = '' as $fn$
declare
  t text[] := public.guide_name_words_v1(p_typed);
  n text[] := public.guide_name_words_v1(p_name);
  k int := cardinality(n); m int := cardinality(t); gl int;
  forms text[] := '{}'; anch boolean[] := '{}'; fs text[] := '{}'; ts text[] := '{}'; ns text[] := '{}'; nk1 text[] := '{}'; nk2 text[] := '{}';
  i int; j int; x int; w text; ws text; fit boolean; fit_a boolean;
  all_fit boolean := true; any_a boolean := false; any_fit boolean := false;
  -- nickname>formal pairs, either direction, compared by sound (a starting list, near level only)
  v_nicks constant text[] := array[
    'mike>michael', 'mikey>michael', 'jen>jennifer', 'jenny>jennifer', 'jun>junior', 'jun>juan', 'jun>jose', 'jhun>junior', 'bong>ramon', 'bong>ferdinand',
    'bong>benjamin', 'bob>robert', 'rob>robert', 'bobby>robert', 'bill>william', 'will>william', 'billy>william', 'liz>elizabeth', 'beth>elizabeth', 'betty>elizabeth',
    'tony>anthony', 'tony>antonio', 'joe>joseph', 'joey>joseph', 'nick>nicholas', 'nico>nicolas', 'ben>benjamin', 'dan>daniel', 'danny>daniel', 'kate>katherine',
    'kat>katherine', 'katie>katherine', 'cathy>catherine', 'tess>teresa', 'ging>virginia', 'jay>jason', 'chris>christopher', 'chris>christian', 'chris>christine',
    'rey>reynaldo', 'andy>andrew', 'drew>andrew', 'alex>alexander', 'alex>alexandra', 'sandy>alexandra', 'sam>samuel', 'sam>samantha', 'pat>patricia', 'pat>patrick',
    'trish>patricia', 'ton>antonio'];
begin
  -- a placeholder or filler name matches nothing; a filler typed text never matches (A1)
  if k = 0 or m = 0 or public.guide_name_filler_v1(array[n[1]]) or public.guide_name_filler_v1(t) then return 0; end if;
  -- A4.5: at most the first 6 typed words are compared (a 20-word text costs the same as a normal name)
  if m > 6 then t := t[1:6]; m := 6; end if;
  -- the forms of the name: each word (only the FIRST is an anchor), the given names joined (3 or more words), the whole name joined (2 or more words)
  for i in 1..k loop forms := forms || n[i]; anch := anch || (i = 1); end loop;
  if k >= 3 then forms := forms || array_to_string(n[1:k - 1], ''); anch := anch || true; end if;
  if k >= 2 then forms := forms || array_to_string(n, ''); anch := anch || true; end if;
  -- the sound forms, once each (A4.5: a sound form of one letter matches nothing, a word of one letter only itself and never anchors a Clear)
  for j in 1..cardinality(forms) loop fs := fs || public.guide_name_sound_v1(forms[j]); end loop;
  for i in 1..m loop ts := ts || public.guide_name_sound_v1(t[i]); end loop;
  i := 0;
  foreach w in array t loop
    i := i + 1; ws := ts[i];
    fit := false; fit_a := false;
    for j in 1..cardinality(forms) loop
      if w = forms[j] or (char_length(ws) >= 2 and ws = fs[j]) then
        fit := true; if anch[j] and char_length(w) >= 2 and char_length(forms[j]) >= 2 then fit_a := true; end if;
      end if;
    end loop;
    all_fit := all_fit and fit; any_a := any_a or fit_a; any_fit := any_fit or fit;
  end loop;
  if all_fit and any_a then return 2; end if;
  if any_fit then return 1; end if;
  -- no typed word fits a word of the name: the near rules, word by word
  gl := case when k = 1 then 1 else k - 1 end;      -- given-name words
  for i in 1..k loop ns := ns || public.guide_name_sound_v1(n[i]); end loop;
  for j in 1..cardinality(v_nicks) loop
    nk1 := nk1 || public.guide_name_sound_v1(split_part(v_nicks[j], '>', 1)); nk2 := nk2 || public.guide_name_sound_v1(split_part(v_nicks[j], '>', 2)); end loop;
  j := 0;
  foreach w in array t loop
    j := j + 1; ws := ts[j];
    for i in 1..k loop
      if char_length(w) >= 5 and char_length(n[i]) >= 5 and public.guide_name_edit1_v1(w, n[i]) then return 1; end if;
      if i <= gl then
        if char_length(w) >= 3 and char_length(n[i]) > char_length(w) and left(n[i], char_length(w)) = w then return 1; end if;
        for x in 1..cardinality(nk1) loop
          if (nk1[x] = ws and nk2[x] = ns[i]) or (nk2[x] = ws and nk1[x] = ns[i]) then return 1; end if;
        end loop;
      end if;
    end loop;
    if m = 1 and gl >= 2 and char_length(w) = 2 and w = left(n[1], 1) || left(n[2], 1) then return 1; end if;
  end loop;
  return 0;
end;
$fn$;

-- the same-guest chain of a confirmed stay (walk back to its first stay, forward to its last), as guide_code_v1 reads it, plus the booking's first name.
-- null when the stay is not a confirmed stay of the house.
create function public.guide_name_chain_v1(p_id uuid) returns jsonb
language plpgsql stable set search_path = '' as $fn$
declare
  v_prop constant uuid := '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
  v_ce record; v_head record; v_end date; v_nights int; v_end_time time; v_names text[]; w text; v_first text;
  v_ph constant text[] := array['reserved', 'airbnb', 'not', 'guest', 'user', 'traveler', 'traveller', 'visitor', 'test', 'admin'];
begin
  select ce.id, ce.checkin_date into v_ce from public.calendar_events ce where ce.id = p_id and ce.property_id = v_prop and ce.status = 'confirmed';
  if not found then return null; end if;
  with recursive back as (
    select v_ce.id as id, v_ce.checkin_date as checkin_date, 0 as depth
    union all
    select p.id, p.checkin_date, b.depth + 1
      from back b
      join lateral (
        select ce.id, ce.checkin_date
          from public.calendar_events ce
         where ce.property_id = v_prop and ce.status = 'confirmed'
           and ce.checkout_date = b.checkin_date and ce.checkin_date < b.checkin_date and ce.id <> b.id
           and public.stay_same_guest_v1(ce.id, b.id)
         order by ce.updated_at desc limit 1
      ) p on true
     where b.depth < 10)
  select ce.id, ce.checkin_date, ce.checkin_time, ce.raw_summary into v_head
    from back join public.calendar_events ce on ce.id = back.id
   order by back.depth desc limit 1;
  with recursive chain as (
    select h.id as id, h.checkout_date as checkout_date, coalesce(h.nights, h.checkout_date - h.checkin_date) as nights, h.checkout_time as checkout_time, 0 as depth
      from public.calendar_events h where h.id = v_head.id
    union all
    select n.id, n.checkout_date, coalesce(c.nights, 0) + n.nights, n.checkout_time, c.depth + 1
      from chain c
      join lateral (
        select ce.id, ce.checkout_date, coalesce(ce.nights, ce.checkout_date - ce.checkin_date) as nights, ce.checkout_time
          from public.calendar_events ce
         where ce.property_id = v_prop and ce.status = 'confirmed'
           and ce.checkin_date = c.checkout_date and ce.checkout_date > c.checkout_date and ce.id <> c.id
           and public.stay_same_guest_v1(c.id, ce.id)
         order by ce.updated_at desc limit 1
      ) n on true
     where c.depth < 10)
  select checkout_date, nights, checkout_time into v_end, v_nights, v_end_time from chain order by depth desc limit 1;
  -- the booking's first name: the first of calendar name, reservation name, direct inquiry name, guest record that is not a placeholder
  select array[ce.guest_name, ar.guest_name, bi.guest_name, g.name] into v_names
    from public.calendar_events ce
    left join public.airbnb_reservations ar on ar.id = ce.linked_reservation_id
    left join public.booking_inquiries bi on bi.id = public.stay_uid_inquiry_v1(ce.uid)
    left join public.guests g on g.id = coalesce(ar.guest_id, bi.guest_id)
   where ce.id = v_head.id;
  foreach w in array coalesce(v_names, '{}') loop
    w := nullif(btrim(split_part(coalesce(btrim(w), ''), ' ', 1)), '');
    if w is not null and lower(w) <> all (v_ph) then v_first := left(w, 60); exit; end if;
  end loop;
  return jsonb_build_object('head_id', v_head.id, 'head_checkin', v_head.checkin_date, 'head_checkin_time', v_head.checkin_time, 'head_raw', v_head.raw_summary,
    'end_checkout', v_end, 'nights', v_nights, 'end_time', v_end_time, 'first_name', v_first);
end;
$fn$;

-- the stay keys of an active answer
create function public.guide_name_keys_v1(p_chain jsonb) returns jsonb
language sql immutable set search_path = '' as $fn$
  select jsonb_build_object('first_name', p_chain->>'first_name', 'checkin_date', (p_chain->>'head_checkin')::date, 'checkout_date', (p_chain->>'end_checkout')::date,
    'checkin_time', p_chain->>'head_checkin_time', 'checkout_time', p_chain->>'end_time', 'nights', (p_chain->>'nights')::int);
$fn$;

-- off | on | approve_all (a value nobody knows is read as approve_all: the safe side)
create function public.guide_name_mode_v1() returns text
language sql stable set search_path = '' as $fn$
  select case coalesce((select a.value #>> '{}' from public.app_settings a where a.key = 'guide_name_mode'), 'on')
           when 'on' then 'on' when 'off' then 'off' else 'approve_all' end;
$fn$;

-- the stays a cleaned name matches. Returns {open:[chain], future:chain|null, recent:boolean, near:chain|null}:
--   open   = clear match on a chain open now (Manila today from check-in minus 3 to chain check-out plus 1), in the house first
--   future = clear match on a chain more than 3 days away (the earliest), recent = clear match on a chain that ended within 14 days
--   near   = the best near match among chains open now (in the house first, then the soonest)
-- Name sources per stay: calendar name, linked reservation name, direct inquiry name (booking_inquiries.guest_name), guest record, guest profile display name, companions on file, and names of rows of
-- guide_name_signins with status approved on the same stay (never a filler name). Placeholder names match nothing.
create function public.guide_name_classify_v1(p_key text) returns jsonb
language plpgsql stable set search_path = '' as $fn$
declare
  v_prop constant uuid := '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
  v_today date := (now() at time zone 'Asia/Manila')::date;
  c record; r record; v_chain jsonb; v_head uuid; v_best int; v_rows jsonb := '[]'::jsonb;
  v_open jsonb := '[]'::jsonb; v_future jsonb; v_recent boolean := false; v_near jsonb; v_ci date; v_end date;
begin
  if public.guide_name_filler_v1(public.guide_name_words_v1(p_key)) or cardinality(public.guide_name_words_v1(p_key)) = 0 then
    return jsonb_build_object('open', '[]'::jsonb, 'future', null, 'recent', false, 'near', null);
  end if;
  for c in
    select ce.id, ce.guest_name as n1, ar.guest_name as n2, bi.guest_name as n3, coalesce(ar.guest_id, bi.guest_id) as gid
      from public.calendar_events ce
      left join public.airbnb_reservations ar on ar.id = ce.linked_reservation_id
      left join public.booking_inquiries bi on bi.id = public.stay_uid_inquiry_v1(ce.uid)
     where ce.property_id = v_prop and ce.status = 'confirmed' and ce.checkout_date >= v_today - 14 and ce.checkin_date <= v_today + 400
  loop
    v_chain := public.guide_name_chain_v1(c.id);
    if v_chain is null then continue; end if;
    v_head := (v_chain->>'head_id')::uuid;
    select max(public.guide_name_rate_v1(p_key, q.x)) into v_best from (
      select c.n1 as x
      union all select c.n2
      union all select c.n3
      union all select g.name from public.guests g where g.id = c.gid
      union all select d.display_name from public.guest_profile_details d where d.guest_id = c.gid
      union all select k.name from public.guest_companions k where k.guest_id = c.gid
      union all select s.name_key from public.guide_name_signins s
                 where s.status = 'approved' and s.calendar_event_id = v_head and s.name_key ~ '^[a-z ]+$'
                   and not public.guide_name_filler_v1(public.guide_name_words_v1(s.name_key))
    ) q where q.x is not null;
    if coalesce(v_best, 0) >= 1 then
      v_rows := v_rows || jsonb_build_object('h', v_head, 'r', v_best, 'c', v_chain);
    end if;
  end loop;
  for r in
    select t.h, max(t.r) as rate, (array_agg(t.c))[1] as c
      from jsonb_to_recordset(v_rows) as t(h uuid, r int, c jsonb)
     group by t.h
     order by (case when ((array_agg(t.c))[1]->>'head_checkin')::date <= v_today then 0 else 1 end), ((array_agg(t.c))[1]->>'head_checkin')::date, t.h
  loop
    v_ci := (r.c->>'head_checkin')::date; v_end := (r.c->>'end_checkout')::date;
    if r.rate = 2 then
      if v_today >= v_ci - 3 and v_today <= v_end + 1 then v_open := v_open || r.c;
      elsif v_today < v_ci - 3 then
        if v_future is null then v_future := r.c; end if;
      elsif v_today > v_end + 1 then v_recent := true;
      end if;
    elsif r.rate = 1 and v_near is null and v_today >= v_ci - 3 and v_today <= v_end + 1 then
      v_near := r.c;
    end if;
  end loop;
  return jsonb_build_object('open', v_open, 'future', v_future, 'recent', v_recent, 'near', v_near);
end;
$fn$;

-- distinct people with a pending name in 24 hours, for fuse 1 (the 40 fuse): one per address (a device only when there is no address) and name (A4.1): a device id is invented by the caller, so it never adds a person.
create function public.guide_name_people_v1() returns int
language sql stable set search_path = '' as $fn$
  select count(*)::int from (
    select distinct coalesce(s.addr_key, s.device_hash, s.id::text) as who, coalesce(s.name_key, s.id::text) as nk
      from public.guide_name_signins s where s.first_seen_at > now() - interval '24 hours' and s.status <> 'matched') x;
$fn$;

-- devices that hold a name session on a stay in the last 24 hours (the 6 devices per stay cap). A phone that types its name again is one device (null device id: the row counts as one).
-- p_dev and p_row are the caller's own device and row: they are not counted (the question is whether one MORE device may be let in).
create function public.guide_name_devices_v1(p_event uuid, p_dev text, p_row uuid) returns int
language sql stable set search_path = '' as $fn$
  select count(distinct coalesce(n.device_hash, n.id::text))::int
    from public.guide_sessions s join public.guide_name_signins n on n.id = s.name_signin_id
   where n.calendar_event_id = p_event and s.created_at > now() - interval '24 hours'
     and n.id is distinct from p_row and (p_dev is null or n.device_hash is distinct from p_dev);
$fn$;

-- thread + session for a sign-in row. Returns the token, or null when the stay already has 20 sessions today (guide_session_v1's cap).
create function public.guide_name_mint_v1(p_row uuid, p_event uuid, p_checkin date, p_checkout date, p_label text, p_raw text, p_via text) returns text
language plpgsql volatile set search_path = '' as $fn$
declare
  v_prop constant uuid := '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
  v_n int; v_thread uuid; v_token text; v_exp timestamptz := ((p_checkout + 2)::timestamp at time zone 'Asia/Manila');
begin
  perform pg_advisory_xact_lock(hashtext('guide_name_stay:' || p_event::text));
  select count(*) into v_n from public.guide_sessions s join public.guide_threads t on t.id = s.thread_id
   where t.calendar_event_id = p_event and s.created_at > now() - interval '1 day';
  if v_n >= 20 then return null; end if;
  insert into public.guide_threads(property_id, calendar_event_id, checkin_date, checkout_date, guest_label, channel)
  values (v_prop, p_event, p_checkin, p_checkout, left(coalesce(nullif(p_label, ''), 'Guest'), 60), case when coalesce(p_raw, '') ilike 'direct%' then 'direct' else 'airbnb' end)
  on conflict (calendar_event_id) do update
     set checkout_date = excluded.checkout_date,
         guest_label = case when nullif(p_label, '') is not null then excluded.guest_label else public.guide_threads.guest_label end,
         channel = excluded.channel
  returning id into v_thread;
  v_token := encode(extensions.gen_random_bytes(32), 'hex');
  insert into public.guide_sessions(token_hash, thread_id, expires_at, via, name_signin_id)
  values (encode(extensions.digest(v_token, 'sha256'), 'hex'), v_thread, v_exp, p_via, p_row);
  return v_token;
end;
$fn$;

revoke all on function public.guide_name_fold_v1(text), public.guide_name_words_v1(text), public.guide_name_sound_v1(text), public.guide_name_edit1_v1(text, text), public.guide_name_filler_v1(text[]),
  public.guide_name_rate_v1(text, text), public.guide_name_chain_v1(uuid), public.guide_name_keys_v1(jsonb), public.guide_name_mode_v1(),
  public.guide_name_classify_v1(text), public.guide_name_mint_v1(uuid, uuid, date, date, text, text, text), public.guide_name_people_v1(), public.guide_name_devices_v1(uuid, text, uuid)
  from public, anon, authenticated, service_role;

-- 4. the three replaced bodies ----------------------------------------------------------------------------------------------------------------------------------------------------
-- guide_token_thread_v1: V8 body plus the liveness rule for sessions with via set. A session with via null behaves exactly as before.
create or replace function public.guide_token_thread_v1(p_token text) returns uuid
language sql stable security definer set search_path = '' as $fn$
  select s.thread_id from public.guide_sessions s
   where p_token is not null and char_length(p_token) between 32 and 128
     and s.token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex')
     and s.expires_at > now()
     and (s.via is null or exists (
           select 1 from public.guide_name_signins n join public.calendar_events ce on ce.id = n.calendar_event_id
            where n.id = s.name_signin_id and n.status in ('matched', 'approved')
              and ce.status = 'confirmed' and ce.checkin_date = n.stay_checkin
              and (now() at time zone 'Asia/Manila')::date >= n.stay_checkin - 3))
   limit 1;
$fn$;
revoke all on function public.guide_token_thread_v1(text) from public, anon, authenticated, service_role;

-- guide_thread_v1: V8 body; a name sign-in session answers reason 'session' (messages stay with code and date sign-ins)
create or replace function public.guide_thread_v1(p_token text, p_since timestamptz default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $fn$
declare v_thread uuid := public.guide_token_thread_v1(p_token); v_t public.guide_threads%rowtype;
begin
  if v_thread is null then return jsonb_build_object('ok', false, 'reason', 'session'); end if;
  if exists (select 1 from public.guide_sessions s where s.token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex') and s.via is not null) then
    return jsonb_build_object('ok', false, 'reason', 'session'); end if;
  update public.guide_threads set guest_read_at = now() where id = v_thread returning * into v_t;
  return jsonb_build_object('ok', true, 'thread_id', v_t.id, 'status', v_t.status, 'staff_read_at', v_t.staff_read_at,
    'messages', coalesce((select jsonb_agg(jsonb_build_object('id', m.id, 'from', m.sender, 'body', m.body,
        'at', m.created_at, 'client_msg_id', m.client_msg_id) order by m.created_at)
      from (select * from public.guide_messages
             where thread_id = v_thread and (p_since is null or created_at > p_since)
             order by created_at desc limit 200) m), '[]'::jsonb));
end;
$fn$;
revoke all on function public.guide_thread_v1(text, timestamptz) from public, anon, authenticated, service_role;
grant execute on function public.guide_thread_v1(text, timestamptz) to anon, authenticated;

-- guide_send_v1: V8 body; a name sign-in session answers reason 'session'
create or replace function public.guide_send_v1(p_token text, p_body text, p_client_msg_id text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $fn$
declare v_thread uuid := public.guide_token_thread_v1(p_token); v_body text := btrim(coalesce(p_body, '')); v_id uuid; v_at timestamptz; v_recent int;
begin
  if v_thread is null then return jsonb_build_object('ok', false, 'reason', 'session'); end if;
  if exists (select 1 from public.guide_sessions s where s.token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex') and s.via is not null) then
    return jsonb_build_object('ok', false, 'reason', 'session'); end if;
  if char_length(v_body) not between 1 and 2000 then return jsonb_build_object('ok', false, 'reason', 'length'); end if;
  if p_client_msg_id is null or char_length(p_client_msg_id) not between 8 and 80 then
    return jsonb_build_object('ok', false, 'reason', 'client_msg_id'); end if;
  select id, created_at into v_id, v_at from public.guide_messages where thread_id = v_thread and client_msg_id = p_client_msg_id;
  if found then return jsonb_build_object('ok', true, 'id', v_id, 'at', v_at, 'already', true); end if;
  select count(*) into v_recent from public.guide_messages
   where thread_id = v_thread and sender = 'guest' and created_at > now() - interval '1 hour';
  if v_recent >= 30 then return jsonb_build_object('ok', false, 'reason', 'rate'); end if;
  select count(*) into v_recent from public.guide_messages
   where thread_id = v_thread and sender = 'guest' and created_at > now() - interval '24 hours';
  if v_recent >= 200 then return jsonb_build_object('ok', false, 'reason', 'rate'); end if;
  insert into public.guide_messages(thread_id, sender, body, client_msg_id)
  values (v_thread, 'guest', v_body, p_client_msg_id) returning id, created_at into v_id, v_at;
  update public.guide_threads set last_guest_at = v_at, status = 'open' where id = v_thread;
  return jsonb_build_object('ok', true, 'id', v_id, 'at', v_at);
end;
$fn$;
revoke all on function public.guide_send_v1(text, text, text) from public, anon, authenticated, service_role;
grant execute on function public.guide_send_v1(text, text, text) to anon, authenticated;

-- 5. guest: type a name -----------------------------------------------------------------------------------------------------------------------------------------------------------
-- Answers, and nothing else: {ok:true,state:'active',token,pass,first_name,checkin_date,checkout_date,checkin_time,checkout_time,nights} | {ok:true,state:'guest',pass}
-- | {ok:true,state:'blocked'} | {ok:false,outcome:'slow_down'}. pass is 64 hex; when nothing was stored it is random and unknown to the server.
create function public.guide_name_v1(p_name text, p_device text)
returns jsonb language plpgsql volatile security definer set search_path = '' set lock_timeout = '2s' as $fn$
declare
  v_prop constant uuid := '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
  v_today date := (now() at time zone 'Asia/Manila')::date;
  v_pass text := encode(extensions.gen_random_bytes(32), 'hex');
  v_guest constant text := 'guest';
  -- letters kept in the typed text: Latin (with accents) and the scripts a guest may type that the word rules cannot read (Greek, Cyrillic, Armenian, Hebrew, Arabic, Indic, Burmese, Georgian, Khmer, Thai, Lao, Hangul, kana, CJK, full-width, and the precomposed Vietnamese block)
  v_latin constant text := 'A-Za-z\u00C0-\u024F';
  -- A6.3: what is inside those ranges but is not a letter or a mark (x and division signs, digits of every script, punctuation, format and invisible letters) is never kept
  v_x constant text := '\u00D7\u00F7\u0375\u037E\u0384-\u0385\u0387\u03F6\u0482\u0488-\u0489\u055A-\u055F\u0589-\u058F\u05BE\u05C0\u05C3\u05C6\u05F3-\u060F\u061B-\u061F\u0660-\u066D\u06D4\u06DD-\u06DE\u06E9\u06F0-\u06F9\u06FD-\u06FE\u0700-\u070F\u07C0-\u07C9\u07F6-\u07F9\u07FE-\u07FF\u0830-\u083E\u085E\u0888\u0890-\u0891\u08E2\u0964-\u0970\u09E6-\u09EF\u09F2-\u09FB\u09FD\u0A66-\u0A6F\u0A76\u0AE6-\u0AF1\u0B66-\u0B70\u0B72-\u0B77\u0BE6-\u0BFA\u0C66-\u0C7F\u0C84\u0CE6-\u0CEF\u0D4F\u0D58-\u0D5E\u0D66-\u0D79\u0DE6-\u0DEF\u0DF4\u0E3F\u0E4F-\u0E5B\u0ED0-\u0ED9\u1040-\u104F\u1090-\u1099\u109E-\u109F\u10FB\u115F-\u1160\u17B4-\u17B5\u17D4-\u17D6\u17D8-\u17DB\u17E0-\u17F9\u309B-\u309C\u30A0\u30FB';
  v_other constant text := '\u0370-\u03FF\u0400-\u052F\u0530-\u058F\u0590-\u08FF\u0900-\u0DFF\u0E00-\u0EFF\u1000-\u109F\u10A0-\u10FF\u1100-\u11FF\u1780-\u17FF\u1E00-\u1EFF\u3040-\u30FF\u3400-\u4DBF\u4E00-\u9FFF\uAC00-\uD7AF\uFF21-\uFF3A\uFF41-\uFF5A';
  v_words text[]; v_key text; v_typed text; v_filler boolean; v_foreign int;
  v_addr text; v_dev text; v_nh text; v_mode text; v_n int; v_id uuid;
  v_dev_known boolean := false; v_addr_known boolean := false; v_dev_n int := 0; v_addr_n int := 0; v_dm int := 0; v_am int := 0;
  v_cls jsonb; v_open jsonb; v_chain jsonb; v_ev uuid; v_sci date; v_sco date;
  v_level text := 'none'; v_status text := 'pending'; v_r text := 'm'; v_skip boolean := false; v_token text; v_first timestamptz;
begin
  -- 1. clean. Nothing checkable (an HM booking code goes to guide_code_v1, under 2 letters): guest, nothing stored, no key made.
  if p_name is null or p_name ~* '^\s*HM[A-Za-z0-9]{8}\s*$' then
    return jsonb_build_object('ok', true, 'state', v_guest, 'pass', v_pass); end if;
  v_words := public.guide_name_words_v1(p_name);
  v_key := left(array_to_string(v_words, ' '), 40);
  -- letters outside a-z that guide_name_fold_v1 does not turn into a-z (A4.4, A6.2): every other script, the Latin letters it does not know, and the precomposed Vietnamese block. European Latin letters (š č ł đ ø ß ...) are folded and stay ordinary names.
  -- Explicit ranges, not [[:alpha:]]: the database collation decides what that class holds.
  v_foreign := char_length(regexp_replace(public.guide_name_fold_v1(regexp_replace(left(p_name, 200), '[' || v_x || ']', '', 'g')), '[^\u00C0-\u024F' || v_other || ']', '', 'g'));
  if char_length(replace(v_key, ' ', '')) + v_foreign < 2 then
    return jsonb_build_object('ok', true, 'state', v_guest, 'pass', v_pass); end if;
  v_filler := public.guide_name_filler_v1(v_words);            -- A1: level none, never matched
  v_typed := left(btrim(regexp_replace(regexp_replace(translate(left(p_name, 200), '-', ' '), '[^' || v_latin || v_other || ' ]|[' || v_x || ']', '', 'g'), '\s+', ' ', 'g')), 40);
  if v_foreign > 0 then
    -- A3.10: a name in another script cannot be compared: level none, a row and an alert for the admin, never matched. Its key is the typed text, so two different names stay two people.
    v_filler := true; v_key := left(lower(v_typed), 40); end if;
  v_addr := md5(coalesce('ip:' || public.guide_client_addr_v1(), 'dev:' || left(nullif(btrim(p_device), ''), 80), 'anon'));
  v_dev := case when p_device ~ '^[A-Za-z0-9_-]{8,40}$' then md5(p_device) end;
  v_nh := left(md5(v_key || v_addr), 16);
  perform pg_advisory_xact_lock(hashtext('guide_name:' || v_addr));

  -- retention by UPDATE (no delete in the expand phase), 200 rows a call each:
  --  (a) at 30 days the device and address keys and the typed text go even when the stay still runs; the name key stays until the stay is over (a match for a stay months away must keep working)
  update public.guide_name_signins
     set device_hash = null, addr_key = null, typed_name = null
   where id in (select s.id from public.guide_name_signins s
                 where s.scrubbed_at is null and s.first_seen_at < now() - interval '30 days' and s.stay_checkout is not null and s.stay_checkout + 2 >= v_today
                   and (s.device_hash is not null or s.addr_key is not null or s.typed_name is not null)
                 order by s.first_seen_at limit 200 for update skip locked);
  --  (b) a row older than 30 days whose stay is over (or that never had one) loses every personal field
  update public.guide_name_signins
     set typed_name = null, name_key = null, device_hash = null, addr_key = null, status = 'ended', scrubbed_at = now()
   where id in (select s.id from public.guide_name_signins s
                 where s.scrubbed_at is null and s.first_seen_at < now() - interval '30 days' and (s.stay_checkout is null or s.stay_checkout + 2 < v_today)
                 order by s.first_seen_at limit 200 for update skip locked);
  -- the gn keys are trimmed by the existing sweep, only when a row older than 3 days exists (guide_sweep_v1 deletes attempts older than 2 days; the trim in guide_session_v1 stops once the page drops date + letter)
  if exists (select 1 from public.guide_auth_attempts where left(client, 3) in ('gna', 'gnd', 'gnc') and at < now() - interval '3 days') then
    begin
      perform public.guide_sweep_v1();
    exception when others then null;
    end;
  end if;

  -- 2. blocked: a live block for this device, or for this address and name
  if exists (select 1 from public.guide_name_signins b
              where b.status = 'blocked' and b.block_until > now()
                and ((v_dev is not null and b.device_hash = v_dev) or (b.addr_key = v_addr and b.name_key = v_key))) then
    return jsonb_build_object('ok', true, 'state', 'blocked'); end if;

  -- mode off: no name is checked, no row, no alert
  v_mode := public.guide_name_mode_v1();
  if v_mode = 'off' then return jsonb_build_object('ok', true, 'state', v_guest, 'pass', v_pass); end if;

  -- 3. caps before any match, hits included.
  select count(*) into v_n from public.guide_auth_attempts where client = 'gnc:' || v_addr and at > now() - interval '15 minutes';
  if v_n >= 30 then return jsonb_build_object('ok', false, 'outcome', 'slow_down'); end if;
  -- fuse 2: 2,000 names (one gna row per new address + name) in 24 hours; past it an address with no row today is not checked. The per-call gnc rows are not counted: one address could fill the fuse with them.
  select count(*) into v_n from public.guide_auth_attempts where left(client, 4) = 'gna:' and at > now() - interval '24 hours';
  if v_n >= 2000 and not exists (select 1 from public.guide_auth_attempts a where a.at > now() - interval '24 hours' and (a.client = 'gnc:' || v_addr or a.client like 'gna:' || v_addr || ':%')) then
    return jsonb_build_object('ok', true, 'state', v_guest, 'pass', v_pass); end if;
  insert into public.guide_auth_attempts(client, tried_date, ok) values ('gnc:' || v_addr, null, false);
  v_addr_known := exists (select 1 from public.guide_auth_attempts a where a.client like 'gna:' || v_addr || ':' || v_nh || ':_' and a.at > now() - interval '24 hours');
  select count(distinct split_part(a.client, ':', 3)) into v_addr_n from public.guide_auth_attempts a
   where a.client like 'gna:' || v_addr || ':%' and a.tried_date is null and a.at > now() - interval '24 hours';
  if v_dev is not null then
    v_dev_known := exists (select 1 from public.guide_auth_attempts a where a.client like 'gnd:' || v_dev || ':' || v_nh || ':_' and a.at > now() - interval '24 hours');
    select count(distinct split_part(a.client, ':', 3)) into v_dev_n from public.guide_auth_attempts a
     where a.client like 'gnd:' || v_dev || ':%' and a.tried_date is null and a.at > now() - interval '24 hours';
  end if;
  if (v_dev is not null and not v_dev_known and v_dev_n >= 3) or (not v_addr_known and v_addr_n >= 8) then
    return jsonb_build_object('ok', true, 'state', v_guest, 'pass', v_pass); end if;

  -- match (a filler name or a name in another script is level none and never matched: A1, A3.10)
  if v_filler then
    v_cls := jsonb_build_object('open', '[]'::jsonb, 'future', null, 'recent', false, 'near', null);
  else
    v_cls := public.guide_name_classify_v1(v_key);
  end if;
  v_open := v_cls->'open';
  if jsonb_array_length(v_open) >= 2 then
    v_level := 'two'; v_r := 'h';
  elsif jsonb_array_length(v_open) = 1 or jsonb_typeof(v_cls->'future') = 'object' then
    -- a clear match on a stay open now, or on a stay more than 3 days away (recognised, opens nothing early)
    v_chain := case when jsonb_array_length(v_open) = 1 then v_open->0 else v_cls->'future' end;
    v_ev := (v_chain->>'head_id')::uuid; v_r := 'h';
    if v_mode = 'approve_all' then
      v_level := 'clear';                                    -- waits for a tap (A3.3: nothing is minted or stored as matched)
    else
      -- 5. guess tripwire, applied to every clear match, a future one included (A3.2): it opens or is stored as matched only when this device has under 2 and this address under 3
      --    earlier names marked m in 24 hours. This name's own earlier miss (the booking arrived after it was typed) is not counted.
      if v_dev is not null then
        select count(distinct split_part(a.client, ':', 3)) into v_dm from public.guide_auth_attempts a
         where a.client like 'gnd:' || v_dev || ':%:m' and a.at > now() - interval '24 hours' and split_part(a.client, ':', 3) <> v_nh;
      end if;
      select count(distinct split_part(a.client, ':', 3)) into v_am from public.guide_auth_attempts a
       where a.client like 'gna:' || v_addr || ':%:m' and a.at > now() - interval '24 hours' and split_part(a.client, ':', 3) <> v_nh;
      if v_dm >= 2 or v_am >= 3 then
        v_level := 'held';
      elsif jsonb_array_length(v_open) = 1 then
        -- 6. stay cap: 6 devices per stay per 24 hours (a device that holds a name session; a phone typing its name again is the same device), the 7th is held
        perform pg_advisory_xact_lock(hashtext('guide_name_stay:' || v_ev::text));
        if public.guide_name_devices_v1(v_ev, v_dev, null) >= 6 then
          v_level := 'held';
        else
          -- the 20 sessions per thread per day of guide_session_v1: over it the answer is guest, never busy, nothing stored
          select count(*) into v_n from public.guide_sessions s join public.guide_threads t on t.id = s.thread_id
           where t.calendar_event_id = v_ev and s.created_at > now() - interval '1 day';
          if v_n >= 20 then v_skip := true; else v_level := 'clear'; v_status := 'matched'; end if;
        end if;
      else
        v_level := 'clear'; v_status := 'matched';
      end if;
    end if;
  elsif (v_cls->>'recent')::boolean then
    v_r := 'h'; v_skip := true;                                                                                          -- ended within 14 days: nothing stored
  elsif jsonb_typeof(v_cls->'near') = 'object' then
    v_chain := v_cls->'near'; v_ev := (v_chain->>'head_id')::uuid; v_level := 'near'; v_r := 'n';
  end if;
  if v_chain is not null then v_sci := (v_chain->>'head_checkin')::date; v_sco := (v_chain->>'end_checkout')::date; end if;

  -- the name now counts against the caps (one pair per new name; the same name again writes nothing)
  if not v_addr_known then
    insert into public.guide_auth_attempts(client, tried_date, ok) values ('gna:' || v_addr || ':' || v_nh || ':' || v_r, null, v_r = 'h'); end if;
  if v_dev is not null and not v_dev_known then
    insert into public.guide_auth_attempts(client, tried_date, ok) values ('gnd:' || v_dev || ':' || v_nh || ':' || v_r, null, v_r = 'h'); end if;
  if v_skip then return jsonb_build_object('ok', true, 'state', v_guest, 'pass', v_pass); end if;

  if v_status = 'pending' then
    -- A3.4: the same phone (device known, same address, same name) typing again takes its new pass on its open row and replaces the old one: no new row, no new alert,
    -- and no fuse (the row already exists). With no device id a new row is allowed; the fuse counts that address and name once.
    if v_dev is not null then
      select r.id into v_id from public.guide_name_signins r
       where r.status = 'pending' and r.device_hash = v_dev and r.addr_key = v_addr and r.name_key = v_key and r.first_seen_at > now() - interval '24 hours'
       order by r.first_seen_at, r.id limit 1 for update;
      if found then
        update public.guide_name_signins
           set pass_hash = encode(extensions.digest(v_pass, 'sha256'), 'hex'), level = v_level, typed_name = case when v_level = 'clear' then null else v_typed end,
               calendar_event_id = v_ev, stay_checkin = v_sci, stay_checkout = v_sco, last_seen_at = now()
         where id = v_id;
        return jsonb_build_object('ok', true, 'state', v_guest, 'pass', v_pass);
      end if;
    end if;
    -- fuse 1: 40 people (a device, or an address when there is none, with a name) in 24 hours; past it an unmatched name gets guest, no row, no push (a clear match was served above)
    if v_level <> 'clear' and public.guide_name_people_v1() >= 40 then
      return jsonb_build_object('ok', true, 'state', v_guest, 'pass', v_pass); end if;
  end if;

  if v_status = 'matched' then
    -- A4.7: this phone's own old pending row for the same name ends (it leaves the Staff list), and a matched row of the same phone, address, name and stay is reused with the new pass:
    -- a retype never leaves an orphan and never adds a row. With no device id a new row is made (the caps above still hold).
    if v_dev is not null then
      update public.guide_name_signins set status = 'ended' where status = 'pending' and device_hash = v_dev and addr_key = v_addr and name_key = v_key;
      select r.id into v_id from public.guide_name_signins r
       where r.status = 'matched' and r.device_hash = v_dev and r.addr_key = v_addr and r.name_key = v_key and r.calendar_event_id = v_ev
       order by r.first_seen_at, r.id limit 1 for update;
      -- A6.4: a retype mints at most 6 tokens a day per device and stay (A6.8: a slow phone can lose an answer and try again); over it the answer is guest, the phone's row takes the new pass and nothing is minted
      select count(*) into v_n from public.guide_sessions s join public.guide_name_signins x on x.id = s.name_signin_id
       where x.device_hash = v_dev and x.calendar_event_id = v_ev and s.created_at > now() - interval '1 day';
      if v_n >= 6 then
        if v_id is not null then
          update public.guide_name_signins set pass_hash = encode(extensions.digest(v_pass, 'sha256'), 'hex'), last_seen_at = now() where id = v_id; end if;
        return jsonb_build_object('ok', true, 'state', v_guest, 'pass', v_pass);
      end if;
    end if;
    if v_id is not null then
      update public.guide_name_signins set pass_hash = encode(extensions.digest(v_pass, 'sha256'), 'hex'), stay_checkin = v_sci, stay_checkout = v_sco, last_seen_at = now() where id = v_id;
    else
      insert into public.guide_name_signins(property_id, status, level, typed_name, name_key, calendar_event_id, stay_checkin, stay_checkout, pass_hash, device_hash, addr_key, last_seen_at)
      values (v_prop, 'matched', 'clear', null, v_key, v_ev, v_sci, v_sco, encode(extensions.digest(v_pass, 'sha256'), 'hex'), v_dev, v_addr, now())
      returning id into v_id;
    end if;
    if v_today < v_sci - 3 then
      return jsonb_build_object('ok', true, 'state', v_guest, 'pass', v_pass);            -- more than 3 days away: matched, no token
    end if;
    v_token := public.guide_name_mint_v1(v_id, v_ev, v_sci, v_sco, v_chain->>'first_name', v_chain->>'head_raw', 'name');
    if v_token is null then
      update public.guide_name_signins set status = 'ended' where id = v_id;
      return jsonb_build_object('ok', true, 'state', v_guest, 'pass', v_pass);
    end if;
    return jsonb_build_object('ok', true, 'state', 'active', 'token', v_token, 'pass', v_pass) || public.guide_name_keys_v1(v_chain);
  end if;

  -- a pending row. A new row for the same address and name copies the oldest pending sibling's clock (clearing the browser does not restart it)
  select min(s.first_seen_at) into v_first from public.guide_name_signins s
   where s.addr_key = v_addr and s.name_key = v_key and s.status = 'pending' and s.first_seen_at > now() - interval '24 hours';
  insert into public.guide_name_signins(property_id, status, level, typed_name, name_key, calendar_event_id, stay_checkin, stay_checkout, pass_hash, device_hash, addr_key, first_seen_at, last_seen_at)
  values (v_prop, 'pending', v_level, case when v_level = 'clear' then null else v_typed end, v_key, v_ev, v_sci, v_sco,
          encode(extensions.digest(v_pass, 'sha256'), 'hex'), v_dev, v_addr, coalesce(v_first, now()), now());
  return jsonb_build_object('ok', true, 'state', v_guest, 'pass', v_pass);
exception when lock_not_available or deadlock_detected then
  return jsonb_build_object('ok', false, 'outcome', 'slow_down');       -- A4.3: a lock wait or a deadlock never raises to the guest
end;
$fn$;
revoke all on function public.guide_name_v1(text, text) from public, anon, authenticated, service_role;
grant execute on function public.guide_name_v1(text, text) to anon, authenticated;

-- 6. guest: the pass check ----------------------------------------------------------------------------------------------------------------------------------------------------------
-- {ok:true,state:'guest'} (also an unknown pass) | {ok:false,outcome:'slow_down'} (a lock wait or a deadlock) | {ok:true,state:'active',token,first_name,checkin_date,checkout_date,checkin_time,checkout_time,nights} (token null when the
-- row already holds a live session, unless p_need) | {ok:true,state:'closed'} | {ok:true,state:'blocked'}. Each call re-reads the stay and re-runs the match for pending rows
-- (level none, near or two may become a match, under the same guess limit; held never opens by itself). 120 checks per pass per Manila day: past that the normal rules still
-- decide guest, closed or blocked, and the stay keys are repeated only for a stay open now whose pass already holds a live session; nothing is minted.
create function public.guide_name_check_v1(p_pass text, p_need boolean default false)
returns jsonb language plpgsql volatile security definer set search_path = '' set lock_timeout = '2s' as $fn$
declare
  v_today date := (now() at time zone 'Asia/Manila')::date;
  v_guest constant jsonb := '{"ok": true, "state": "guest"}'::jsonb;
  n public.guide_name_signins%rowtype; v_ce record; v_chain jsonb; v_end date; v_mode text; v_cls jsonb; v_open jsonb; v_token text; v_fut boolean; v_nh text;
  v_over boolean := false; v_n int; v_dm int := 0; v_am int := 0; v_ev uuid; v_sci date; v_sco date; v_live boolean; v_old text[]; v_exp timestamptz; v_have jsonb;
begin
  if p_pass is null or p_pass !~ '^[a-f0-9]{64}$' then return v_guest; end if;
  select * into n from public.guide_name_signins where pass_hash = encode(extensions.digest(p_pass, 'sha256'), 'hex') for update;
  if not found then return v_guest; end if;
  if n.checks_day is distinct from v_today then
    update public.guide_name_signins set checks_day = v_today, checks_n = 1, last_seen_at = now() where id = n.id;
  elsif n.checks_n >= 120 then
    v_over := true;
  else
    update public.guide_name_signins set checks_n = checks_n + 1, last_seen_at = now() where id = n.id;
  end if;

  if n.status = 'ended' then return jsonb_build_object('ok', true, 'state', 'closed'); end if;
  if n.status = 'blocked' then
    if n.block_until is null or n.block_until > now() then return jsonb_build_object('ok', true, 'state', 'blocked'); end if;
    if not v_over then update public.guide_name_signins set status = 'ended' where id = n.id; end if;
    return jsonb_build_object('ok', true, 'state', 'closed');
  end if;

  if n.status = 'pending' then
    if n.first_seen_at + interval '24 hours' <= now() then
      if not v_over then update public.guide_name_signins set status = 'ended' where id = n.id; end if;        -- past 120 checks nothing is written, the answer is the same
      return jsonb_build_object('ok', true, 'state', 'closed');
    end if;
    if v_over then return v_guest; end if;
    v_mode := public.guide_name_mode_v1();
    -- A6.2: a key with a character outside a-z and space is a name in another script (or a mixed one): it never opens by itself, whatever its a-z letters match
    if v_mode = 'off' or n.name_key is null or n.name_key !~ '^[a-z ]*$' then return v_guest; end if;
    v_cls := public.guide_name_classify_v1(n.name_key);
    v_open := v_cls->'open';
    if jsonb_array_length(v_open) >= 2 then
      update public.guide_name_signins set level = 'two', calendar_event_id = null, stay_checkin = null, stay_checkout = null where id = n.id and (level <> 'two' or calendar_event_id is not null);
      return v_guest;
    elsif jsonb_array_length(v_open) = 1 or jsonb_typeof(v_cls->'future') = 'object' then
      v_fut := jsonb_array_length(v_open) = 0;
      v_chain := case when v_fut then v_cls->'future' else v_open->0 end;
      v_ev := (v_chain->>'head_id')::uuid; v_sci := (v_chain->>'head_checkin')::date; v_sco := (v_chain->>'end_checkout')::date;
      if v_mode = 'approve_all' or n.level = 'held' then
        -- held never opens by itself; approve_all waits for a tap. The booking picked is kept current.
        update public.guide_name_signins set calendar_event_id = v_ev, stay_checkin = v_sci, stay_checkout = v_sco,
               level = case when v_mode = 'approve_all' then 'clear' else level end,
               typed_name = case when v_mode = 'approve_all' then null else typed_name end       -- a clear row stores no typed text
         where id = n.id and (calendar_event_id is distinct from v_ev or stay_checkin is distinct from v_sci or stay_checkout is distinct from v_sco);
        return v_guest;
      end if;
      -- level none, near, two or clear: the same guess limit as a typed name, not counting this row's own name (a booking that arrives after the name was typed is a late booking, not a guess)
      v_nh := case when n.name_key is not null and n.addr_key is not null then left(md5(n.name_key || n.addr_key), 16) end;
      if n.device_hash is not null then
        select count(distinct split_part(a.client, ':', 3)) into v_dm from public.guide_auth_attempts a
         where a.client like 'gnd:' || n.device_hash || ':%:m' and a.at > now() - interval '24 hours' and split_part(a.client, ':', 3) is distinct from v_nh; end if;
      if n.addr_key is not null then
        select count(distinct split_part(a.client, ':', 3)) into v_am from public.guide_auth_attempts a
         where a.client like 'gna:' || n.addr_key || ':%:m' and a.at > now() - interval '24 hours' and split_part(a.client, ':', 3) is distinct from v_nh; end if;
      if v_dm >= 2 or v_am >= 3 then
        update public.guide_name_signins set level = 'held', calendar_event_id = v_ev, stay_checkin = v_sci, stay_checkout = v_sco where id = n.id;
        return v_guest;
      end if;
      if v_fut then
        -- recognised, opens nothing early
        update public.guide_name_signins set status = 'matched', level = 'clear', typed_name = null, calendar_event_id = v_ev, stay_checkin = v_sci, stay_checkout = v_sco where id = n.id;
        return v_guest;
      end if;
      -- stay cap: 6 devices per stay per 24 hours (A3.2), counted when a token is minted
      perform pg_advisory_xact_lock(hashtext('guide_name_stay:' || v_ev::text));
      if public.guide_name_devices_v1(v_ev, n.device_hash, n.id) >= 6 then
        update public.guide_name_signins set level = 'held', calendar_event_id = v_ev, stay_checkin = v_sci, stay_checkout = v_sco where id = n.id;
        return v_guest;
      end if;
      update public.guide_name_signins set status = 'matched', level = 'clear', typed_name = null, calendar_event_id = v_ev, stay_checkin = v_sci, stay_checkout = v_sco where id = n.id;
      v_token := public.guide_name_mint_v1(n.id, v_ev, v_sci, v_sco, v_chain->>'first_name', v_chain->>'head_raw', 'name');
      if v_token is null then return v_guest; end if;
      return jsonb_build_object('ok', true, 'state', 'active', 'token', v_token) || public.guide_name_keys_v1(v_chain);
    elsif jsonb_typeof(v_cls->'near') = 'object' and n.level = 'none' then
      v_chain := v_cls->'near';
      update public.guide_name_signins set level = 'near', calendar_event_id = (v_chain->>'head_id')::uuid, stay_checkin = (v_chain->>'head_checkin')::date,
             stay_checkout = (v_chain->>'end_checkout')::date where id = n.id;
    end if;
    return v_guest;
  end if;

  -- matched or approved: re-read the stay
  select ce.status, ce.checkin_date into v_ce from public.calendar_events ce where ce.id = n.calendar_event_id;
  v_chain := case when n.calendar_event_id is null then null else public.guide_name_chain_v1(n.calendar_event_id) end;
  if v_chain is null or v_ce.checkin_date is null then return v_guest; end if;          -- cancelled, blocked or gone: the token is already dead (liveness rule)
  v_end := (v_chain->>'end_checkout')::date;
  if v_end + 1 < v_today then
    update public.guide_name_signins set status = 'ended' where id = n.id;
    return jsonb_build_object('ok', true, 'state', 'closed');
  end if;
  if v_over then
    -- past 120 checks: no writes, no token. The stay keys only for a stay open now whose pass already holds a live session on the stay's current dates.
    if v_today >= v_ce.checkin_date - 3 and v_ce.checkin_date = n.stay_checkin
       and exists (select 1 from public.guide_sessions s where s.name_signin_id = n.id and s.expires_at > now()) then
      return jsonb_build_object('ok', true, 'state', 'active', 'token', null) || public.guide_name_keys_v1(v_chain);
    end if;
    return v_guest;
  end if;
  v_exp := ((v_end + 2)::timestamp at time zone 'Asia/Manila');
  if v_ce.checkin_date is distinct from n.stay_checkin then
    -- the stay moved: its old sessions end, the row follows the new dates, a new session is minted when the new window is open
    update public.guide_sessions set expires_at = now() where name_signin_id = n.id and expires_at > now();
    update public.guide_name_signins set stay_checkin = v_ce.checkin_date, stay_checkout = v_end where id = n.id;
    n.stay_checkin := v_ce.checkin_date;
  elsif v_end is distinct from n.stay_checkout then
    -- the stay got shorter or longer: live sessions follow it
    update public.guide_sessions set expires_at = v_exp where name_signin_id = n.id and expires_at > now();
    update public.guide_name_signins set stay_checkout = v_end where id = n.id;
  end if;
  if v_today < n.stay_checkin - 3 then return v_guest; end if;
  select exists (select 1 from public.guide_sessions s where s.name_signin_id = n.id and s.expires_at > now()) into v_live;
  if v_live then
    v_have := jsonb_build_object('ok', true, 'state', 'active', 'token', null) || public.guide_name_keys_v1(v_chain);
    if p_need is not true then return v_have; end if;
    -- A7.1: the phone lost its token (the pass proves it is the same phone): a fresh one replaces it, under the same limits; over a limit the old sessions are left alone
    v_mode := public.guide_name_mode_v1();
    if v_mode = 'off' or (v_mode = 'approve_all' and n.status = 'matched') then return v_have; end if;
    select count(*) into v_n from public.guide_sessions s where s.name_signin_id = n.id and s.created_at > now() - interval '1 day';
    if v_n >= 6 then return v_have; end if;
    perform pg_advisory_xact_lock(hashtext('guide_name_stay:' || n.calendar_event_id::text));
    select array_agg(s.token_hash) into v_old from public.guide_sessions s where s.name_signin_id = n.id and s.expires_at > now();
    v_token := public.guide_name_mint_v1(n.id, n.calendar_event_id, v_ce.checkin_date, v_end, v_chain->>'first_name', v_chain->>'head_raw',
                                         case when n.status = 'approved' then 'approved' else 'name' end);
    if v_token is null then return v_have; end if;
    update public.guide_sessions set expires_at = now() where token_hash = any (v_old);
    return jsonb_build_object('ok', true, 'state', 'active', 'token', v_token) || public.guide_name_keys_v1(v_chain);
  end if;
  -- no live session: a new token only when the mode allows it (A3.3), the day's 6 tokens per pass are not used up and the stay has under 6 devices (A3.2)
  v_mode := public.guide_name_mode_v1();
  if v_mode = 'off' then return v_guest; end if;
  if v_mode = 'approve_all' and n.status = 'matched' then
    -- in approve_all a name waits for a tap: the matched row goes back to pending, level clear, with a fresh 24 hours
    update public.guide_name_signins set status = 'pending', level = 'clear', first_seen_at = now() where id = n.id;
    return v_guest;
  end if;
  select count(*) into v_n from public.guide_sessions s where s.name_signin_id = n.id and s.created_at > now() - interval '1 day';
  if v_n >= 6 then return v_guest; end if;
  perform pg_advisory_xact_lock(hashtext('guide_name_stay:' || n.calendar_event_id::text));
  -- an approved row is never refused by the 6-device cap (A4.2: an admin decided it; the 6 tokens a day and the 20 sessions a stay still hold); a matched row over it is held for a tap
  if n.status <> 'approved' and public.guide_name_devices_v1(n.calendar_event_id, n.device_hash, n.id) >= 6 then
    update public.guide_name_signins set status = 'pending', level = 'held', first_seen_at = now() where id = n.id;
    return v_guest;
  end if;
  v_token := public.guide_name_mint_v1(n.id, n.calendar_event_id, v_ce.checkin_date, v_end, v_chain->>'first_name', v_chain->>'head_raw',
                                       case when n.status = 'approved' then 'approved' else 'name' end);
  if v_token is null then return v_guest; end if;
  return jsonb_build_object('ok', true, 'state', 'active', 'token', v_token) || public.guide_name_keys_v1(v_chain);
exception when lock_not_available or deadlock_detected then
  return jsonb_build_object('ok', false, 'outcome', 'slow_down');       -- A6.1: the page keeps what is on the phone for this answer
end;
$fn$;
revoke all on function public.guide_name_check_v1(text,boolean) from public, anon, authenticated, service_role;
grant execute on function public.guide_name_check_v1(text,boolean) to anon, authenticated;

-- 7. staff ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------
-- The pending names (one entry per name; a filler name is one entry per row; real names first, so filler rows never push a real name off the 20), the stays an admin can pick
-- (by the end of the guest's chain: a guest whose first stay has ended and who is still in the house is listed), the fuse and the mode.
create function public.staff_guide_names_v1(p_property_id uuid default '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'::uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $fn$
declare
  v_today date := (now() at time zone 'Asia/Manila')::date;
  v_mode text := public.guide_name_mode_v1();
begin
  if not coalesce(public.current_staff_authorized('manage_guest_inbox', p_property_id), false) then
    raise exception using errcode = '42501', message = 'staff access denied'; end if;
  if p_property_id is distinct from '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'::uuid then
    return jsonb_build_object('names', '[]'::jsonb, 'stays', '[]'::jsonb, 'fuse', false, 'mode', v_mode, 'single_property', true); end if;
  return jsonb_build_object(
    'names', coalesce((
      select jsonb_agg(e.j order by e.fl, e.fs, e.id) from (
        select x.first_seen_at as fs, x.id, x.fl,
               jsonb_build_object(
                 'id', x.id,
                 'typed_name', coalesce(x.typed_name, initcap(x.name_key)),
                 'level', x.level,
                 'note', case x.level
                           when 'clear' then case when v_mode = 'approve_all' then 'Matches a booking. Approve-all mode is on.' else 'Matches a booking.' end
                           when 'near' then 'Close to a name on a booking.'
                           when 'two' then 'Matches two stays in the window.'
                           when 'held' then case when x.nd >= 2 or x.na >= 3 then 'Matched after ' || greatest(x.nd, x.na) || ' other names.' else 'Many phones for this stay today.' end
                           else 'No booking name looks like this.' end,
                 'first_seen_at', x.first_seen_at,
                 'closes_at', x.first_seen_at + interval '24 hours',
                 'phones', x.phones,
                 'likely', case when ce.id is null then null else jsonb_build_object('calendar_event_id', ce.id, 'guest_name', ce.guest_name,
                             'checkin_date', coalesce(x.stay_checkin, ce.checkin_date), 'checkout_date', coalesce(x.stay_checkout, ce.checkout_date),
                             'in_house', v_today between coalesce(x.stay_checkin, ce.checkin_date) and coalesce(x.stay_checkout, ce.checkout_date)) end) as j
          from (
            select distinct on (p.gk) p.*,
                   (select count(distinct coalesce(q.device_hash, q.id::text)) from (
                      select s.* , case when public.guide_name_filler_v1(public.guide_name_words_v1(s.name_key)) then s.id::text else s.name_key end as gk
                        from public.guide_name_signins s where s.property_id = p_property_id and s.status = 'pending' and s.first_seen_at + interval '24 hours' > now()) q
                     where q.gk = p.gk) as phones,
                   (select count(distinct split_part(a.client, ':', 3)) from public.guide_auth_attempts a
                     where p.device_hash is not null and a.client like 'gnd:' || p.device_hash || ':%:m' and a.at between p.first_seen_at - interval '24 hours' and p.first_seen_at) as nd,
                   (select count(distinct split_part(a.client, ':', 3)) from public.guide_auth_attempts a
                     where p.addr_key is not null and a.client like 'gna:' || p.addr_key || ':%:m' and a.at between p.first_seen_at - interval '24 hours' and p.first_seen_at) as na
              from (
                select s.*, case when public.guide_name_filler_v1(public.guide_name_words_v1(s.name_key)) then s.id::text else s.name_key end as gk,
                       public.guide_name_filler_v1(public.guide_name_words_v1(s.name_key)) as fl
                  from public.guide_name_signins s
                 where s.property_id = p_property_id and s.status = 'pending' and s.first_seen_at + interval '24 hours' > now()) p
             order by p.gk, p.first_seen_at, p.id) x
          left join public.calendar_events ce on ce.id = x.calendar_event_id
         order by x.fl, x.first_seen_at, x.id limit 20) e), '[]'::jsonb),
    'stays', coalesce((
      select jsonb_agg(z.j order by z.in_house desc, z.ci, z.id) from (
        select h.id, h.checkin_date as ci, (v_today between h.checkin_date and (ch.c->>'end_checkout')::date) as in_house,
               jsonb_build_object('calendar_event_id', h.id, 'guest_name', h.guest_name, 'checkin_date', h.checkin_date, 'checkout_date', (ch.c->>'end_checkout')::date,
                 'in_house', v_today between h.checkin_date and (ch.c->>'end_checkout')::date, 'opens_on', h.checkin_date - 3) as j
          from public.calendar_events h
          cross join lateral (select public.guide_name_chain_v1(h.id) as c) ch
         where h.property_id = p_property_id and h.status = 'confirmed' and h.checkin_date <= v_today + 30 and h.checkout_date >= v_today - 120
           and not exists (select 1 from public.calendar_events a where a.property_id = h.property_id and a.status = 'confirmed' and a.id <> h.id
                              and a.checkout_date = h.checkin_date and public.stay_same_guest_v1(a.id, h.id))
           and ch.c is not null and (ch.c->>'end_checkout')::date + 1 >= v_today
         order by in_house desc, ci, h.id limit 12) z), '[]'::jsonb),
    'fuse', public.guide_name_people_v1() >= 40,
    'mode', v_mode);
end;
$fn$;

-- approve | block | reopen. Locks this row and every row with the same name (a filler name: that row only) in id order, then acts on the rows each action reaches (A3.6, A3.7):
--   approve  this row and the pending rows of the same name that are still on the list (first seen under 24 hours ago)
--   block    on a pending row: this row and the pending rows of the same name. On an approved or matched row: this row and the approved or matched rows of the same name on the SAME stay.
--   reopen   on a blocked row: the rows blocked in the same action (same name, same decision time). On an approved row: the approved rows of the same name on the same stay, and every
--            matched row of that stay whose name no longer matches the stay without the approved name goes back to pending with it. Reopen restarts the 24 hours and ends the sessions.
--            Block of an approved row runs the same demotion of dependents (A4.6).
create function public.staff_guide_name_decide_v1(p_id uuid, p_action text, p_calendar_event_id uuid default null)
returns jsonb language plpgsql volatile security definer set search_path = '' as $fn$
declare
  v_prop constant uuid := '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
  v_today date := (now() at time zone 'Asia/Manila')::date;
  n public.guide_name_signins%rowtype; v_filler boolean; v_ids uuid[]; v_aff int := 0; v_new text; v_before text; v_chain jsonb; v_ev uuid; v_end date; v_head uuid; v_ci date;
  d record; v_cls jsonb;
begin
  if not coalesce(public.current_staff_authorized('manage_guest_inbox', v_prop), false) then
    raise exception using errcode = '42501', message = 'staff access denied'; end if;
  if p_action is null or p_action not in ('approve', 'block', 'reopen') then
    raise exception using errcode = '22023', message = 'guide name action'; end if;
  select * into n from public.guide_name_signins where id = p_id;
  if not found or n.property_id <> v_prop then return jsonb_build_object('ok', false, 'reason', 'not_found', 'status', null); end if;
  v_filler := n.name_key is not null and public.guide_name_filler_v1(public.guide_name_words_v1(n.name_key));
  perform 1 from public.guide_name_signins s
   where s.id = p_id or (not v_filler and n.name_key is not null and s.name_key = n.name_key and s.property_id = v_prop)
   order by s.id for update;
  select * into n from public.guide_name_signins where id = p_id;       -- re-read under the lock: a second admin may have decided first
  v_before := n.status;
  if (p_action = 'approve' and n.status = 'approved') or (p_action = 'block' and n.status = 'blocked') or (p_action = 'reopen' and n.status = 'pending') then
    return jsonb_build_object('ok', true, 'status', n.status, 'affected', 0, 'already', true); end if;
  if (p_action = 'approve' and n.status <> 'pending') or (p_action = 'block' and n.status not in ('pending', 'approved', 'matched'))
     or (p_action = 'reopen' and n.status not in ('blocked', 'approved')) then
    return jsonb_build_object('ok', false, 'reason', 'decided', 'status', n.status); end if;

  -- the rows this action reaches (this row always; the same name only for a name that is not a filler)
  select array_agg(s.id order by s.id) into v_ids from public.guide_name_signins s
   where s.id = p_id
      or (not v_filler and n.name_key is not null and s.property_id = v_prop and s.name_key = n.name_key and (
            (p_action = 'approve' and s.status = 'pending' and s.first_seen_at + interval '24 hours' > now())
         or (p_action = 'block' and n.status = 'pending' and s.status = 'pending')
         or (p_action = 'block' and n.status <> 'pending' and s.status in ('approved', 'matched') and s.calendar_event_id is not distinct from n.calendar_event_id)
         or (p_action = 'reopen' and n.status = 'blocked' and s.status = 'blocked' and s.decided_at is not distinct from n.decided_at)
         or (p_action = 'reopen' and n.status = 'approved' and s.status = 'approved' and s.calendar_event_id is not distinct from n.calendar_event_id)));

  if p_action = 'approve' then
    if n.first_seen_at + interval '24 hours' <= now() then
      update public.guide_name_signins set status = 'ended' where id = p_id;
      return jsonb_build_object('ok', false, 'reason', 'decided', 'status', 'ended'); end if;
    v_ev := coalesce(p_calendar_event_id, n.calendar_event_id);
    v_chain := case when v_ev is null then null else public.guide_name_chain_v1(v_ev) end;
    if v_chain is null or (v_chain->>'end_checkout')::date + 1 < v_today then
      return jsonb_build_object('ok', false, 'reason', 'stay', 'status', n.status); end if;
    v_head := (v_chain->>'head_id')::uuid; v_end := (v_chain->>'end_checkout')::date; v_ci := (v_chain->>'head_checkin')::date;
    update public.guide_name_signins set status = 'approved', calendar_event_id = v_head, stay_checkin = v_ci, stay_checkout = v_end,
           decided_at = now(), decided_by = auth.uid(), block_until = null
     where id = any (v_ids) and status = 'pending';
    get diagnostics v_aff = row_count;
    v_new := 'approved'; v_ev := v_head;
  elsif p_action = 'block' then
    update public.guide_name_signins set status = 'blocked', block_until = now() + interval '7 days', decided_at = now(), decided_by = auth.uid()
     where id = any (v_ids) and status in ('pending', 'approved', 'matched');
    get diagnostics v_aff = row_count;
    update public.guide_sessions set expires_at = now() where name_signin_id = any (v_ids) and expires_at > now();
    v_new := 'blocked'; v_ev := n.calendar_event_id;
  else
    update public.guide_name_signins set status = 'pending', block_until = null, decided_at = null, decided_by = null, first_seen_at = now()
     where id = any (v_ids) and status in ('blocked', 'approved');
    get diagnostics v_aff = row_count;
    update public.guide_sessions set expires_at = now() where name_signin_id = any (v_ids) and expires_at > now();
    v_new := 'pending'; v_ev := n.calendar_event_id;
  end if;
  if p_action in ('block', 'reopen') and v_before = 'approved' and n.calendar_event_id is not null then
    -- A3.7: a row that matched this stay only through the approved name goes back to pending and its sessions end. Each matched row of the stay is matched again without the approved name.
    for d in select s.id, s.name_key from public.guide_name_signins s
              where s.status = 'matched' and s.calendar_event_id = n.calendar_event_id and s.name_key is not null and s.id <> all (v_ids)
              order by s.id for update loop
      v_cls := public.guide_name_classify_v1(d.name_key);
      if not (exists (select 1 from jsonb_array_elements(v_cls->'open') e where (e->>'head_id')::uuid = n.calendar_event_id)
              or (jsonb_typeof(v_cls->'future') = 'object' and (v_cls->'future'->>'head_id')::uuid = n.calendar_event_id)) then
        update public.guide_name_signins set status = 'pending', level = 'none', first_seen_at = now() where id = d.id;
        update public.guide_sessions set expires_at = now() where name_signin_id = d.id and expires_at > now();
        v_aff := v_aff + 1;
      end if;
    end loop;
  end if;
  insert into public.admin_audit_log(property_id, entity_table, entity_id, action, before_state, after_state, reason, actor_user_id)
  values (v_prop, 'guide_name_signins', p_id, 'update', jsonb_build_object('status', v_before),
          jsonb_build_object('status', v_new, 'calendar_event_id', v_ev, 'affected', v_aff), 'Guide name ' || p_action, auth.uid());
  return jsonb_build_object('ok', true, 'status', v_new, 'affected', v_aff, 'already', false);
end;
$fn$;

-- the switch: on | approve_all | off. No screen in this build; it is run on the owner's word.
create function public.staff_guide_name_mode_v1(p_mode text)
returns jsonb language plpgsql volatile security definer set search_path = '' as $fn$
declare
  v_prop constant uuid := '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
  v_old text;
begin
  if not coalesce(public.current_staff_authorized('manage_guest_inbox', v_prop), false) then
    raise exception using errcode = '42501', message = 'staff access denied'; end if;
  if p_mode is null or p_mode not in ('on', 'approve_all', 'off') then
    raise exception using errcode = '22023', message = 'guide name mode'; end if;
  v_old := public.guide_name_mode_v1();
  insert into public.app_settings(key, value) values ('guide_name_mode', to_jsonb(p_mode))
  on conflict (key) do update set value = excluded.value;
  insert into public.admin_audit_log(property_id, entity_table, entity_id, action, before_state, after_state, reason, actor_user_id)
  values (v_prop, 'app_settings', md5('guide_name_mode')::uuid, 'update', jsonb_build_object('mode', v_old), jsonb_build_object('mode', p_mode), 'Guide name mode', auth.uid());
  return jsonb_build_object('ok', true, 'mode', p_mode, 'previous', v_old);
end;
$fn$;
revoke all on function public.staff_guide_names_v1(uuid), public.staff_guide_name_decide_v1(uuid, text, uuid), public.staff_guide_name_mode_v1(text)
  from public, anon, authenticated, service_role;
grant execute on function public.staff_guide_names_v1(uuid), public.staff_guide_name_decide_v1(uuid, text, uuid), public.staff_guide_name_mode_v1(text) to authenticated;

-- 8. push the owner and admin phones on a new pending name ---------------------------------------------------------------------------------------------------------------------
-- Written like guide_messages_push_trg (V8). A second pending row for the same address and name (the same phone again, the browser cleared) raises no second alert.
-- Until notify-staff-inbox is deployed with the kind guide_name it answers bad_kind and nothing is sent. At most one push per 15 minutes is enforced there.
create function public.guide_name_signins_push_trg() returns trigger
language plpgsql security definer set search_path = '' as $fn$
declare v_secret text;
begin
  if new.status <> 'pending' then return null; end if;
  if exists (select 1 from public.guide_name_signins s
              where s.id <> new.id and s.status = 'pending' and s.addr_key = new.addr_key and s.name_key = new.name_key
                and s.first_seen_at > now() - interval '24 hours') then return null; end if;
  if to_regnamespace('net') is null or to_regclass('vault.decrypted_secrets') is null then return null; end if;
  begin
    execute $q$select decrypted_secret from vault.decrypted_secrets where name = 'cascade_cron_shared_secret' limit 1$q$ into v_secret;
    if v_secret is null then return null; end if;
    perform net.http_post(
      url := 'https://qkgfhsdppslwunarczeq.supabase.co/functions/v1/notify-staff-inbox',
      headers := jsonb_build_object('Content-Type', 'application/json', 'x-cascade-cron-secret', v_secret),
      body := jsonb_build_object('kind', 'guide_name'));
  exception when others then
    raise warning 'guide_name_signins_push_trg: could not queue the push (%)', sqlstate;
  end;
  return null;
end;
$fn$;
revoke all on function public.guide_name_signins_push_trg() from public, anon, authenticated, service_role;
create trigger guide_name_signins_push after insert on public.guide_name_signins
  for each row when (new.status = 'pending') execute function public.guide_name_signins_push_trg();

-- 9. read-back: the release must have landed as written (a failure rolls everything back) --------------------------------------------------------------------------------------------
do $$
declare f text;
begin
  foreach f in array array['public.guide_name_v1(text,text)', 'public.guide_name_check_v1(text,boolean)', 'public.guide_thread_v1(text,timestamptz)', 'public.guide_send_v1(text,text,text)'] loop
    if not has_function_privilege('anon', f, 'execute') or not has_function_privilege('authenticated', f, 'execute') or has_function_privilege('service_role', f, 'execute') then
      raise exception 'guide_name: grants are wrong on %', f using errcode = '55000'; end if;
  end loop;
  foreach f in array array['public.staff_guide_names_v1(uuid)', 'public.staff_guide_name_decide_v1(uuid,text,uuid)', 'public.staff_guide_name_mode_v1(text)'] loop
    if has_function_privilege('anon', f, 'execute') or not has_function_privilege('authenticated', f, 'execute') or has_function_privilege('service_role', f, 'execute') then
      raise exception 'guide_name: grants are wrong on %', f using errcode = '55000'; end if;
  end loop;
  foreach f in array array['public.guide_token_thread_v1(text)', 'public.guide_name_words_v1(text)', 'public.guide_name_sound_v1(text)', 'public.guide_name_edit1_v1(text,text)',
      'public.guide_name_filler_v1(text[])', 'public.guide_name_rate_v1(text,text)', 'public.guide_name_chain_v1(uuid)', 'public.guide_name_classify_v1(text)',
      'public.guide_name_keys_v1(jsonb)', 'public.guide_name_mint_v1(uuid,uuid,date,date,text,text,text)', 'public.guide_name_mode_v1()', 'public.guide_name_people_v1()',
      'public.guide_name_devices_v1(uuid,text,uuid)', 'public.guide_name_signins_push_trg()'] loop
    if has_function_privilege('anon', f, 'execute') or has_function_privilege('authenticated', f, 'execute') or has_function_privilege('service_role', f, 'execute') then
      raise exception 'guide_name: a client role can run the internal function %', f using errcode = '55000'; end if;
  end loop;
  if has_table_privilege('anon', 'public.guide_name_signins', 'select') or has_table_privilege('authenticated', 'public.guide_name_signins', 'select')
     or has_table_privilege('service_role', 'public.guide_name_signins', 'select') or not (select relrowsecurity from pg_class where oid = 'public.guide_name_signins'::regclass) then
    raise exception 'guide_name: the table is open to a client role or has no RLS' using errcode = '55000'; end if;
  if (select count(*) from pg_policies where schemaname = 'public' and tablename = 'app_settings' and policyname like 'app_settings_guide_name_mode_closed_%' and permissive = 'RESTRICTIVE') <> 5 then
    raise exception 'guide_name: the guide_name_mode policies are missing' using errcode = '55000'; end if;
  if has_function_privilege('anon', 'public.guide_session_v1(date,text,text,uuid)', 'execute') is not true or to_regprocedure('public.guide_code_v1(text,text)') is null then
    raise exception 'guide_name: guide_session_v1 or guide_code_v1 changed' using errcode = '55000'; end if;
end $$;
