-- PREPARED, NOT RUN. Makes dining_spots match the guest guide's dining list (Welcome-To-Cascades- index.html, DINE, 30 Dec 2026)
-- for name, area, link and map pin. 4 rows renamed and re-linked, 9 rows added. No row is deleted or switched off.
-- Not added, the guide gives no map pin and lat/lng are required: Sarangani Highlands; Café Paprika; Tiongson Arcade; Butter and Spoon; Nikko's Brew; Café Santi; Bo's Coffee; Starbucks, National Highway; The Coffee Bar at Gaisano Mall.
-- Rows that are not in the guide stay as they are, for the owner to decide.
begin;

insert into public.dining_spots (property_id, name, address, google_maps_url, lat, lng, cuisine, description, note, sort_order, is_active)
select '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Ranchero & Soluna', 'National Highway, beside Burger King', 'https://www.google.com/maps/dir/?api=1&destination=6.1191831%2C125.1807088&travelmode=driving&dir_action=navigate', 6.1191831, 125.1807088, null, 'One address, two evenings. Ranchero holds the ground floor in timber, glass and trailing greenery. Up the stairs, Soluna opens to the sky: an open-air bar and long tables on patterned tile.', 'One address, two evenings. Ranchero holds the ground floor in timber, glass and trailing greenery. Up the stairs, Soluna opens to the sky: an open-air bar and long tables on patterned tile.', 17, true
 where not exists (select 1 from public.dining_spots where property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' and name = 'Ranchero & Soluna');

insert into public.dining_spots (property_id, name, address, google_maps_url, lat, lng, cuisine, description, note, sort_order, is_active)
select '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Gusteau''s Seafood Market', 'San Miguel Street', 'https://www.google.com/maps/dir/?api=1&destination=6.1149824%2C125.1802763&travelmode=driving&dir_action=navigate', 6.1149824, 125.1802763, null, 'You''ll know it by the giant crab over the door. Choose your seafood by weight at the counter, and it''s cooked to order.', 'You''ll know it by the giant crab over the door. Choose your seafood by weight at the counter, and it''s cooked to order.', 18, true
 where not exists (select 1 from public.dining_spots where property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' and name = 'Gusteau''s Seafood Market');

update public.dining_spots set name = 'Alfonso''s', google_maps_url = 'https://www.google.com/maps/dir/?api=1&destination=6.1176%2C125.1661&travelmode=driving&dir_action=navigate', lat = 6.1176, lng = 125.1661, updated_at = now()
 where property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' and name in ('Alfonso''s Café', 'Alfonso''s');

update public.dining_spots set name = 'Caffe Summit', google_maps_url = 'https://www.google.com/maps/dir/?api=1&destination=6.119749%2C125.189575&travelmode=driving&dir_action=navigate', lat = 6.119749, lng = 125.189575, updated_at = now()
 where property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' and name in ('Grand Summit Breakfast Buffet', 'Caffe Summit');

insert into public.dining_spots (property_id, name, address, google_maps_url, lat, lng, cuisine, description, note, sort_order, is_active)
select '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Mimi''s Diner', 'Mabuhay Road', 'https://www.google.com/maps/dir/?api=1&destination=6.1309283%2C125.1606411&travelmode=driving&dir_action=navigate', 6.1309283, 125.1606411, null, 'A ceiling papered in vinyl, a mirror ball over red booths, and walls of 1970s treasures, from the team behind Lechon ni Mang Thomas.', 'A ceiling papered in vinyl, a mirror ball over red booths, and walls of 1970s treasures, from the team behind Lechon ni Mang Thomas.', 19, true
 where not exists (select 1 from public.dining_spots where property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' and name = 'Mimi''s Diner');

insert into public.dining_spots (property_id, name, address, google_maps_url, lat, lng, cuisine, description, note, sort_order, is_active)
select '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Max''s Restaurant', 'Robinsons Place', 'https://www.google.com/maps/dir/?api=1&destination=6.1215935%2C125.1906922&travelmode=driving&dir_action=navigate', 6.1215935, 125.1906922, null, 'The whole fried chicken that has defined Filipino comfort food since 1945.', 'The whole fried chicken that has defined Filipino comfort food since 1945.', 20, true
 where not exists (select 1 from public.dining_spots where property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' and name = 'Max''s Restaurant');

update public.dining_spots set name = 'Tambilawan', google_maps_url = 'https://www.google.com/maps/dir/?api=1&destination=6.116465%2C125.175685&travelmode=driving&dir_action=navigate', lat = 6.116465, lng = 125.175685, updated_at = now()
 where property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' and name in ('Tambilawan Kamayan', 'Tambilawan');

update public.dining_spots set name = 'Oona Café & Co.', google_maps_url = 'https://www.google.com/maps/dir/?api=1&destination=6.117935%2C125.18949&travelmode=driving&dir_action=navigate', lat = 6.117935, lng = 125.18949, updated_at = now()
 where property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' and name in ('Oona Café', 'Oona Café & Co.');

insert into public.dining_spots (property_id, name, address, google_maps_url, lat, lng, cuisine, description, note, sort_order, is_active)
select '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Coffee Project', null, 'https://www.google.com/maps/dir/?api=1&destination=6.16529%2C125.1959179&travelmode=driving&dir_action=navigate', 6.16529, 125.1959179, 'cafe', 'Famous for its flower-filled rooms, and an easy coffee close to home.', 'Famous for its flower-filled rooms, and an easy coffee close to home.', 21, true
 where not exists (select 1 from public.dining_spots where property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' and name = 'Coffee Project');

insert into public.dining_spots (property_id, name, address, google_maps_url, lat, lng, cuisine, description, note, sort_order, is_active)
select '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Edsai Café', null, 'https://www.google.com/maps/dir/?api=1&destination=6.1298508%2C125.1913247&travelmode=driving&dir_action=navigate', 6.1298508, 125.1913247, 'cafe', 'White arches, marble, olive trees and low gold light, with matcha priced far more gently than the room suggests.', 'White arches, marble, olive trees and low gold light, with matcha priced far more gently than the room suggests.', 22, true
 where not exists (select 1 from public.dining_spots where property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' and name = 'Edsai Café');

insert into public.dining_spots (property_id, name, address, google_maps_url, lat, lng, cuisine, description, note, sort_order, is_active)
select '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Valley High', null, 'https://www.google.com/maps/dir/?api=1&destination=6.1194778%2C125.1799078&travelmode=driving&dir_action=navigate', 6.1194778, 125.1799078, null, 'A row of restaurants with tables on the lawn: steaks, grills, patisserie and coffee, side by side.', 'A row of restaurants with tables on the lawn: steaks, grills, patisserie and coffee, side by side.', 23, true
 where not exists (select 1 from public.dining_spots where property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' and name = 'Valley High');

insert into public.dining_spots (property_id, name, address, google_maps_url, lat, lng, cuisine, description, note, sort_order, is_active)
select '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', 'Gensan High Street', 'Dadiangas', 'https://www.google.com/maps/dir/?api=1&destination=6.1192144%2C125.1725659&travelmode=driving&dir_action=navigate', 6.1192144, 125.1725659, null, 'A covered lane under festoon lights, lined with karaoke rooms, bars and food stalls. Rooms are by the hour.', 'A covered lane under festoon lights, lined with karaoke rooms, bars and food stalls. Rooms are by the hour.', 24, true
 where not exists (select 1 from public.dining_spots where property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' and name = 'Gensan High Street');

insert into public.dining_spots (property_id, name, address, google_maps_url, lat, lng, cuisine, description, note, sort_order, is_active)
select '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd', '7 Monkeys', 'Above Gusteau''s, San Miguel Street', 'https://www.google.com/maps/dir/?api=1&destination=6.1149824%2C125.1802763&travelmode=driving&dir_action=navigate', 6.1149824, 125.1802763, null, 'A hidden room above Gusteau''s on San Miguel Street. Ask any of the staff downstairs and they''ll happily walk you up.', 'A hidden room above Gusteau''s on San Miguel Street. Ask any of the staff downstairs and they''ll happily walk you up.', 25, true
 where not exists (select 1 from public.dining_spots where property_id = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd' and name = '7 Monkeys');

commit;
