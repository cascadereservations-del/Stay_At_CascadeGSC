-- gw-dry-read.sql: read only. The answer to gw-dry.sql's request (run from a temp copy with __ID__ replaced by the K request number).
-- Prints the status, ok, dry, which due list was read and counts by message and channel. Never a booking id, a ref, a name or a text.
begin transaction read only;
\pset format unaligned
\pset tuples_only on
\pset pager off
select 'D http ' || coalesce(r.status_code::text, 'none') || ' timed_out ' || coalesce(r.timed_out::text, '-') || ' error ' || coalesce(nullif(left(r.error_msg, 60), ''), '-')
  || case when r.content is not null and left(ltrim(r.content), 1) = '{' then
       ' ok ' || coalesce((r.content::jsonb)->>'ok', '-') || ' dry ' || coalesce((r.content::jsonb)->>'dry', '-') || ' rpc ' || coalesce((r.content::jsonb)->>'rpc', '-')
       || ' due ' || coalesce(jsonb_array_length((r.content::jsonb)->'due')::text, '-')
     else ' body not json' end
  from net._http_response r where r.id = __ID__;
select 'D row ' || coalesce(x->>'key', '-') || ' ' || coalesce(x->>'channel', x->>'status', '-') || ' x' || count(*)
  from net._http_response r, jsonb_array_elements(case when left(ltrim(r.content), 1) = '{' then (r.content::jsonb)->'due' else '[]'::jsonb end) x
  where r.id = __ID__ group by 1 order by 1;
select 'D rows with an error ' || count(*)
  from net._http_response r, jsonb_array_elements(case when left(ltrim(r.content), 1) = '{' then (r.content::jsonb)->'due' else '[]'::jsonb end) x
  where r.id = __ID__ and (x->>'status' = 'error' or x ? 'problem');
rollback;
