-- Rollback of 20270124000000_item_request_edit.sql (Staff 3.8.6 item 10: admin edit / remove / restore of extra-items requests).
-- Drops the 3 RPCs; every 'removed' request becomes 'cant_get' (resolved_at is already set, so item_requests_resolved_check holds) and keeps its row;
-- puts the s137 status check back; drops item_requests.edited_at; takes the 'removed' filter out of item_requests_v1 and guest_prep_memory_v1
-- (pattern patch: each filter must occur exactly once, else the rollback refuses). Cancelled pushes (push_status 'request_removed') stay unsent.
-- The app keeps working: Edit / Remove / Undo answer PGRST202 and show "Available after the next update".
-- One transaction: a refusal changes nothing.
begin;

do $r$
declare
  v_def text;
  c_v1  constant text := ' and q.status <> ''removed''';
  c_mem constant text := ' and r.status <> ''removed''';
begin
  if to_regprocedure('public.item_request_remove_v1(uuid[])') is null then
    raise exception using errcode = '55000', message = 'item_request_edit rollback: item_request_remove_v1 is missing, so the release is not applied here (nothing to roll back)';
  end if;
  v_def := replace(pg_get_functiondef('public.item_requests_v1(uuid,text)'::regprocedure), chr(13), '');
  if (length(v_def) - length(replace(v_def, c_v1, ''))) / length(c_v1) <> 1 then
    raise exception using errcode = '55000', message = 'item_request_edit rollback: item_requests_v1 does not carry the removed filter exactly once';
  end if;
  execute replace(v_def, c_v1, '');
  v_def := replace(pg_get_functiondef('public.guest_prep_memory_v1(uuid,text)'::regprocedure), chr(13), '');
  if (length(v_def) - length(replace(v_def, c_mem, ''))) / length(c_mem) <> 1 then
    raise exception using errcode = '55000', message = 'item_request_edit rollback: guest_prep_memory_v1 does not carry the removed filter exactly once';
  end if;
  execute replace(v_def, c_mem, '');
end $r$;

drop function public.item_request_edit_v1(uuid, jsonb, text);
drop function public.item_request_remove_v1(uuid[]);
drop function public.item_request_restore_v1(uuid[]);
update public.item_requests set status = 'cant_get' where status = 'removed';
alter table public.item_requests drop constraint item_requests_status_check;
alter table public.item_requests add constraint item_requests_status_check check (status in ('open', 'done', 'cant_get'));
alter table public.item_requests drop column edited_at;
notify pgrst, 'reload schema';
commit;
