-- Rollback of 20270131000100_notes_are_not_items.sql: the prep list reads the whole notes field again. One transaction: a refusal changes nothing.
begin;
do $patch$
declare v_def text; v_md5 text;
begin
  select md5(replace(p.prosrc, chr(13), '')), replace(pg_get_functiondef(p.oid), chr(13), '') into v_md5, v_def
    from pg_proc p where p.oid = to_regprocedure('public.guest_prep_memory_v1(uuid,text)');
  if v_md5 = '99f10df6e8a7ee99c99813e5116037c6' then return; end if;
  if v_md5 is distinct from '358475a019a1b178d839e3baff2838a8' then
    raise exception 'notes are not items rollback: guest_prep_memory_v1 is not a known body (md5 %)', coalesce(v_md5, 'missing') using errcode = '55000';
  end if;
  execute replace(v_def, $b$    -- 23 Dec 2026: only an open note a person marked "Request:" is something to prepare; any other note stays on the guest's own card
    select 4, lpad(u.o::text, 3, '0'), u.label, null, 'preference' from public.guest_request_items_v1(v_prefs) u$b$, $a$    select 4, lpad(u.o::text, 3, '0'), public.staff_redact_v1(left(btrim(u.p), 80)), null, 'preference'
      from unnest(regexp_split_to_array(coalesce(v_prefs, ''), '\s*[\n;,]\s*')) with ordinality u(p, o)
     where btrim(u.p) <> '' and u.o <= 5$a$);
end $patch$;
drop function if exists public.guest_request_items_v1(text);
commit;
