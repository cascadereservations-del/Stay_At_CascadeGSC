-- door_list_supplies_20270217: 20270216 replaced entry_owner_overview_v1 from the 20270121 body and lost the r5 change (20270128000500):
-- the owner's door list leaves out supplies like laundry. This puts it back. Nothing else changes.
do $p$
declare v_sig regprocedure := to_regprocedure('public.entry_owner_overview_v1(uuid)'); v_def text;
  c_old constant text := $a$p.disabled_at is null and p.role <> 'laundry')$a$;
  c_new constant text := $a$p.disabled_at is null and p.role not in ('supplies', 'laundry'))$a$;
begin
  v_def := replace(pg_get_functiondef(v_sig), chr(13), '');
  if v_def is null then raise exception 'entry_owner_overview_v1 is missing' using errcode = '55000'; end if;
  if position(c_new in v_def) = 0 then
    if (length(v_def) - length(replace(v_def, c_old, ''))) / length(c_old) <> 1 then
      raise exception 'entry_owner_overview_v1 is not the 20270216 body' using errcode = '55000';
    end if;
    execute replace(v_def, c_old, c_new);
  end if;
end $p$;
