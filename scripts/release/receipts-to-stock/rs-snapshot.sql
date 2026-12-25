-- rs-snapshot.sql: read-only. Six lines: counts and hashes of stock, purchases, movements, receipt drafts, matches and transactions. No names, no amounts.
-- Equal before and after the release, except where a person used the app in between (say which line and how many rows).
begin transaction read only;
\pset format unaligned
\pset tuples_only on
\pset pager off
select 'I items ' || count(*) || ' on hand ' || coalesce(sum(qty_on_hand), 0) || ' row ' || md5(coalesce(string_agg(to_jsonb(x)::text, ',' order by x.id::text), '')) from public.inventory_items x
union all select 'U purchases ' || count(*) || ' row ' || md5(coalesce(string_agg(to_jsonb(x)::text, ',' order by x.id::text), '')) from public.inventory_purchases x
union all select 'V movements ' || count(*) || ' row ' || md5(coalesce(string_agg(to_jsonb(x)::text, ',' order by x.id::text), '')) from public.inventory_stock_movements x
union all select 'R drafts ' || count(*) || ' row ' || md5(coalesce(string_agg((to_jsonb(x) - 'order_no' - 'tracking_no' - 'photo_sha256')::text, ',' order by x.id::text), '')) from public.inventory_receipt_drafts x
union all select 'A matches ' || count(*) || ' row ' || md5(coalesce(string_agg((to_jsonb(x) - 'forgotten_at' - 'pack_read')::text, ',' order by x.id::text), '')) from public.receipt_item_aliases x
union all select 'T transactions ' || count(*) || ' row ' || md5(coalesce(string_agg(to_jsonb(x)::text, ',' order by x.id::text), '')) from public.transactions x;
rollback;
