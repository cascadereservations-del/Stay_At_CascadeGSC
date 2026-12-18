// Places a guest may name as "where I am from" (record booking phase 2, B-7). parseCity returns a candidate only when it is on this list, so
// a village, condo or street name can never pass as a city. Compact on purpose: Philippine provinces, cities and the larger municipalities
// (all of Soccsksargen and Mindanao's main towns, Metro Manila, the big Visayas and Luzon cities), plus well-known foreign cities where
// Filipinos work or travel from. Names are matched after normPlace(): lower case, no accents or dots, "city"/"of" dropped.

const PH = `Abra|Agusan del Norte|Agusan del Sur|Aklan|Albay|Antique|Apayao|Aurora|Basilan|Bataan|Batanes|Batangas|Benguet|Biliran|Bohol|Bukidnon|Bulacan|Cagayan|Camarines Norte|Camarines Sur|Camiguin|Capiz|Catanduanes|Cavite|Cebu|Cotabato|Davao de Oro|Davao del Norte|Davao del Sur|Davao Occidental|Davao Oriental|Dinagat Islands|Eastern Samar|Guimaras|Ifugao|Ilocos Norte|Ilocos Sur|Iloilo|Isabela|Kalinga|La Union|Laguna|Lanao del Norte|Lanao del Sur|Leyte|Maguindanao|Marinduque|Masbate|Misamis Occidental|Misamis Oriental|Mountain Province|Negros Occidental|Negros Oriental|Northern Samar|Nueva Ecija|Nueva Vizcaya|Occidental Mindoro|Oriental Mindoro|Palawan|Pampanga|Pangasinan|Quezon|Quirino|Rizal|Romblon|Samar|Sarangani|Siquijor|Sorsogon|South Cotabato|Southern Leyte|Sultan Kudarat|Sulu|Surigao del Norte|Surigao del Sur|Tarlac|Tawi-Tawi|Zambales|Zamboanga del Norte|Zamboanga del Sur|Zamboanga Sibugay
|Metro Manila|NCR|Mindanao|Visayas|Luzon|Soccsksargen|Calabarzon|Mimaropa|Caraga|Bicol|Davao Region|Northern Mindanao|Western Visayas|Central Visayas|Eastern Visayas|Central Luzon|BARMM|CAR
|Manila|Quezon City|Caloocan|Las Pinas|Makati|Malabon|Mandaluyong|Marikina|Muntinlupa|Navotas|Paranaque|Pasay|Pasig|San Juan|Taguig|Valenzuela|Pateros
|General Santos|GenSan|Koronadal|Polomolok|Tupi|Tampakan|Tantangan|Surallah|Banga|Norala|Lake Sebu|T'boli|Tboli|Alabel|Glan|Malapatan|Malungon|Maasim|Maitum|Kiamba|Maasim|Kidapawan|Midsayap|Pikit|Makilala|Digos|Panabo|Tagum|Samal|Island Garden City of Samal|Mati|Davao|Isulan|Tacurong|Lebak|Kalamansig|Pagadian|Zamboanga|Dipolog|Dapitan|Ipil|Oroquieta|Ozamiz|Tangub|Cagayan de Oro|CDO|Iligan|Marawi|Malaybalay|Valencia|Butuan|Surigao|Tandag|Bislig|Cotabato City|Lamitan|Jolo|Bongao|Cauayan|Koronadal
|Cebu|Mandaue|Lapu-Lapu|Lapulapu|Talisay|Toledo|Danao|Carcar|Naga|Bogo|Tagbilaran|Dumaguete|Bacolod|Bago|Cadiz|Escalante|Himamaylan|Kabankalan|La Carlota|Sagay|San Carlos|Silay|Sipalay|Victorias|Iloilo|Passi|Roxas|Kalibo|Boracay|Malay|San Jose de Buenavista|Tacloban|Ormoc|Baybay|Maasin|Catbalogan|Calbayog|Borongan|Palo|Carigara
|Baguio|Angeles|Olongapo|San Fernando|Malolos|Meycauayan|San Jose del Monte|Balanga|Cabanatuan|Gapan|Munoz|Palayan|Tarlac|Dagupan|Alaminos|San Carlos|Urdaneta|Laoag|Vigan|Candon|Batac|Tuguegarao|Santiago|Ilagan|Cauayan|Lipa|Batangas|Tanauan|Santo Tomas|Calamba|Santa Rosa|Binan|San Pablo|Cabuyao|San Pedro|Cavite|Bacoor|Imus|Dasmarinas|General Trias|Tagaytay|Trece Martires|Antipolo|Lucena|Tayabas|Legazpi|Naga|Iriga|Ligao|Tabaco|Sorsogon|Masbate|Puerto Princesa|Calapan|Mamburao|Romblon|Boac|Virac
|Hong Kong|Singapore|Dubai|Abu Dhabi|Sharjah|Doha|Riyadh|Jeddah|Dammam|Kuwait|Manama|Muscat|Bangkok|Kuala Lumpur|Jakarta|Hanoi|Saigon|Ho Chi Minh|Macau|Taipei|Tokyo|Osaka|Seoul|Beijing|Shanghai|Guangzhou|Shenzhen|Sydney|Melbourne|Brisbane|Perth|Auckland|Toronto|Vancouver|Calgary|London|Dublin|Paris|Rome|Milan|Madrid|Berlin|Amsterdam|Los Angeles|San Francisco|San Diego|Seattle|Las Vegas|Houston|Chicago|New York|Honolulu|Guam|Saipan|Tel Aviv|Jerusalem`;

export function normPlace(s: string): string {
  return s.normalize('NFD').replace(/\p{M}/gu, '').toLowerCase()
    .replace(/[.'’]/g, '').replace(/[-]/g, ' ')
    .replace(/\bgen\b/g, 'general').replace(/\bsto\b/g, 'santo').replace(/\bsta\b/g, 'santa')
    .split(/\s+/).filter((w) => w && w !== 'city' && w !== 'of' && w !== 'de' && w !== 'del').join(' ');
}

const SET = new Set(PH.split(/[|\n]/).map((x) => normPlace(x)).filter(Boolean));
/** true when the whole text is a known city, municipality, province, region or well-known foreign city */
export function isKnownPlace(s: string): boolean { return SET.has(normPlace(s)); }

// Barangay names that are also municipality names (Bagumbayan, Santo Nino, San Jose, Esperanza): never returned bare, because most guests mean
// the barangay (a street-level place). They count only with "City" attached or when a known province follows; with a known city after the comma
// only that city is kept.
const AMBIGUOUS = new Set(['bagumbayan', 'santo nino', 'san jose', 'esperanza'].map(normPlace));
export function isAmbiguousPlace(s: string): boolean { return AMBIGUOUS.has(normPlace(s)); }
const PROVINCES = new Set(PH.split('\n')[0].split('|').map((x) => normPlace(x)).filter(Boolean));
export function isProvince(s: string): boolean { return PROVINCES.has(normPlace(s)); }
