-- PREPARED, NOT RUN. Nearby places as the owner gave them on 30 Dec 2026: the grocery's name, and the new 7-Eleven on Conel Road.
begin;
update public.pois set name = 'Square Space Mini Grocery', google_maps_url = 'https://maps.app.goo.gl/GeVVnhSYxyp2XgWu6', updated_at = now()
 where property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' and name = 'Square Run Store';
insert into public.pois (property_id, name, category, address, google_maps_url, lat, lng, distance_km, distance_text, hours, description, note, sort_order, is_active)
select '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', '7-Eleven, Conel Road', 'store', 'Conel-Olympog Rd, San Isidro (Lagao 2nd), General Santos City',
       'https://www.google.com/maps/dir/?api=1&destination=6.1434564,125.1887564&travelmode=driving&dir_action=navigate',
       6.1434564, 125.1887564, 1.6, '1.6 km', 'Newly opened, confirm hours',
       'The new 7-Eleven along Conel Road. Snacks, drinks and essentials.', 'About 3 minutes by car.',
       coalesce((select max(sort_order) from public.pois where property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd'), 0) + 1, true
 where not exists (select 1 from public.pois where property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' and name = '7-Eleven, Conel Road');
commit;
