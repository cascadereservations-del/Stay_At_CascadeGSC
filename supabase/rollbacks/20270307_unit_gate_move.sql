-- Rollback of 20270307000000_unit_gate_move.sql: the gate must open in 90 seconds again. Run this one before the rollback of 20270306. run-sql-on-host.sh does NOT wrap a file: this script carries its own begin/commit.
begin;
do $p$
declare v_def text; r record;
begin
  for r in select * from (values
    ('public.unit_status_at_v1(uuid,text,timestamptz)', $a$outings): the main door closes, the gate opens in 3 minutes, or closes when it was open for 5 minutes or more (unit_gate_move; opened just before = somebody came in), and the main door stays closed for 10 minutes or more.$a$, $b$outings): the main door closes, the gate opens in 90 seconds, and the main door stays closed for 10 minutes or more.$b$),
    ('public.unit_status_at_v1(uuid,text,timestamptz)', $a$x.door = 'gate' and x.at between m.at and m.at + interval '3 minutes' and (x.action = 'open' or not exists (select 1 from public.door_sensor_lines y where y.property_id = p_property_id and y.door = 'gate' and y.action = 'open' and y.at between m.at - interval '5 minutes' and m.at))$a$, $b$x.door = 'gate' and x.action = 'open' and x.at between m.at and m.at + interval '90 seconds'$b$),
    ('public.unit_status_at_v1(uuid,text,timestamptz)', $a$<= extract(epoch from o.a) + 300)$a$, $b$<= extract(epoch from o.a) + 120)$b$),
    ('public.unit_status_at_v1(uuid,text,timestamptz)', $a$-- A leaving through a gate that stays open has no gate line.$a$, $b$-- A leaving through a gate that was already open has no gate line.$b$)
  ) v(sig, old, new) loop
    v_def := replace(pg_get_functiondef(to_regprocedure(r.sig)), chr(13), '');
    if v_def is null then raise exception '% is missing', r.sig using errcode = '55000'; end if;
    if position(r.new in v_def) > 0 then continue; end if; -- a second run
    if (length(v_def) - length(replace(v_def, r.old, ''))) / length(r.old) <> 1 then
      raise exception '% is not the expected body', r.sig using errcode = '55000';
    end if;
    execute replace(v_def, r.old, r.new);
  end loop;
end $p$;
delete from supabase_migrations.schema_migrations where version = '20270307000000';
commit;
