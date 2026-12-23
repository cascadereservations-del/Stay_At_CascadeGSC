-- 23 Dec 2026 (Lloyd's screenshot of Today, Staff 3.9.3): private booking notes showed as things to prepare under "From last stay".
-- No begin/commit here: the apply runner wraps the file and the ledger row in one transaction.
--
--   Cause: guest_prep_memory_v1 cut the whole notes field (guest_profile_details.stay_preferences) at every comma, semicolon and line break and gave the first
--   five pieces, 80 characters each, to the cleaner and supplies lists as "Saved preference". The field has been the guest's general notes since s130, so a note
--   about the booking, one marked [hidden] and one already [addressed] all became items.
--   Now: only an open note a person marked "Request:" is an item (guest_request_items_v1). No row is changed; every note stays where it is on the guest's card.
-- The body is patched on an anchor between md5 guards (55000, nothing changes, when it is not the one this was cut from).
-- Rollback: supabase/rollbacks/20270131_notes_are_not_items.sql

-- What a guest's saved notes ask staff to prepare: the open notes a person marked "Request:", nothing else. The notes are read as cascade-staff lib.js reads them
-- (parseNoteList): " || " and line breaks part the notes, " | " parts points; a point is an optional date, [hidden], ! marks and a kind word, then the text and an
-- optional [addressed]. A short list ("Request: extra pillow, baby cot") gives one line each; anything longer stays one line, cut at a word.
create or replace function public.guest_request_items_v1(p_notes text)
returns table(o bigint, label text) language sql immutable set search_path = '' as $$
  with chunk as (select c.t, c.n from regexp_split_to_table(coalesce(p_notes, ''), ' \|\| |\r\n|\r|\n') with ordinality c(t, n)
                  where c.t !~* '^\s*\[hidden\]'),
  point as (select btrim(p.t) t, k.n, p.i from chunk k cross join lateral regexp_split_to_table(regexp_replace(k.t, '^\s*\d{4}-\d{2}-\d{2}:\s*', ''), ' \| ') with ordinality p(t, i)),
  -- [hidden] and [turnover ...] anywhere among the markers in front of the text, or [addressed] behind it: not for this list
  ask as (select btrim(regexp_replace(q.t, '^(!{1,3}\s+)?request:\s*', '', 'i')) t, q.n, q.i from point q
           where q.t ~* '^(!{1,3}\s+)?request:\s*[^[:space:]]' and q.t !~* '^(!{1,3}\s+)?request:\s*\[(hidden|turnover)' and q.t !~* '\[addressed[^]]*\]$'),
  part as (select a.*, (select bool_and(char_length(btrim(x)) <= 40 and x !~ '[.!?:()]') from regexp_split_to_table(a.t, '[;,]') x) short from ask a),
  line as (select btrim(l.t) t, r.n, r.i, l.j from part r cross join lateral regexp_split_to_table(r.t, case when r.short then '[;,]' else '$^' end) with ordinality l(t, j)),
  red as (select btrim(public.staff_redact_v1(l.t)) t, l.n, l.i, l.j from line l where l.t <> '')
  select row_number() over (order by r.n, r.i, r.j), case when char_length(r.t) <= 80 then r.t else regexp_replace(left(r.t, 78), '\s+\S*$', '') || '...' end
    from red r where r.t <> '' order by r.n, r.i, r.j limit 5;
$$;
revoke all on function public.guest_request_items_v1(text) from public, anon, authenticated, service_role;
comment on function public.guest_request_items_v1(text) is 'The things to prepare in a guest''s saved notes: open notes marked "Request:" only. Internal: called only by guest_prep_memory_v1.';

do $patch$
declare v_def text; v_md5 text;
begin
  select md5(replace(p.prosrc, chr(13), '')), replace(pg_get_functiondef(p.oid), chr(13), '') into v_md5, v_def
    from pg_proc p where p.oid = to_regprocedure('public.guest_prep_memory_v1(uuid,text)');
  if v_md5 = '358475a019a1b178d839e3baff2838a8' then return; end if; -- already applied
  if v_md5 is distinct from '99f10df6e8a7ee99c99813e5116037c6' then
    raise exception 'notes are not items: guest_prep_memory_v1 is not a known body (md5 %): re-cut it from the live body', coalesce(v_md5, 'missing') using errcode = '55000';
  end if;
  v_def := replace(v_def, $a$    select 4, lpad(u.o::text, 3, '0'), public.staff_redact_v1(left(btrim(u.p), 80)), null, 'preference'
      from unnest(regexp_split_to_array(coalesce(v_prefs, ''), '\s*[\n;,]\s*')) with ordinality u(p, o)
     where btrim(u.p) <> '' and u.o <= 5$a$, $b$    -- 23 Dec 2026: only an open note a person marked "Request:" is something to prepare; any other note stays on the guest's own card
    select 4, lpad(u.o::text, 3, '0'), u.label, null, 'preference' from public.guest_request_items_v1(v_prefs) u$b$);
  execute v_def;
  select md5(replace(p.prosrc, chr(13), '')) into v_md5 from pg_proc p where p.oid = to_regprocedure('public.guest_prep_memory_v1(uuid,text)');
  if v_md5 is distinct from '358475a019a1b178d839e3baff2838a8' then
    raise exception 'notes are not items: guest_prep_memory_v1 did not reach its known body (md5 %)', v_md5 using errcode = '55000';
  end if;
end $patch$;
