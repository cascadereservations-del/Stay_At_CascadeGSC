begin transaction read only;
select set_config('request.jwt.claims', json_build_object('sub',(select user_id from public.staff_access_profiles where role='owner' and disabled_at is null limit 1),'role','authenticated','aal','aal2','iat',extract(epoch from now())::bigint)::text, true) is not null as claims_set;
with p as (select property_id id from public.transactions group by 1 order by count(*) desc limit 1),
k as (select public.kpi_tab_v1(p.id) j from p),
b as (select public.today_bills_v1(p.id) j from p),
r as (select public.admin_review_queue_v1(p.id) j from p),
m as (select x.n, public.get_hospitality_metrics_v1(p.id,x.s,x.e)->'metrics' j from p, (values('dec',date '2026-12-01',date '2026-12-24'),('nov','2026-11-01','2026-12-01'),('year','2026-01-01','2026-12-24')) x(n,s,e))
select 'target '||(j->'admin'->'target')::text||' net '||(j->'admin'->>'net_month') from k
union all select 'bills '||j::text from b
union all select n||' '||e.key||' '||(e.value->>'value') from m, jsonb_each(j) e where e.key in ('sold_nights','occupancy','adr','accommodation_revenue','cancellation_rate','returning_guest_rate','future_booked_nights')
union all select 'review '||(j - 'rows')::text from r;
rollback;
