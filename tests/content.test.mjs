import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';

const html = await readFile(new URL('../index.html', import.meta.url), 'utf8');
const js = await readFile(new URL('../assets/js/site.js', import.meta.url), 'utf8');

test('public HTML does not expose the exact lot address', () => {
  assert.doesNotMatch(html, /Block\s*47\s*,?\s*Lot\s*39/i);
});

test('public HTML does not claim instant confirmation', () => {
  assert.doesNotMatch(html, /instant confirmation|confirmed immediately|confirms? (?:your stay )?instantly|confirmed the moment we receive|secured when the 50% deposit clears|holds? your dates immediately|held the moment we receive|deposit to confirm|reservation fee holds your dates/i);
});

test('search metadata and the pre-booking FAQ do not publish payment account identifiers', () => {
  const jsonLd = [...html.matchAll(/<script type="application\/ld\+json">([\s\S]*?)<\/script>/g)]
    .map((match) => match[1])
    .join('\n');
  const faq = html.match(/<section[^>]+class="faq-section"[\s\S]*?<\/section>/i)?.[0] ?? '';
  const accountIdentifier = /0956\s*011\s*5744|1094\s*2361\s*1134|Marifel Suzanne B\./i;
  assert.ok(faq, 'FAQ section must be present');
  assert.doesNotMatch(jsonLd, accountIdentifier);
  assert.doesNotMatch(faq, accountIdentifier);
});

test('public HTML does not use unsupported luxury superlatives', () => {
  assert.doesNotMatch(html, /world-class|pinnacle of luxury|bespoke|iconic destinations|elevated stays/i);
});

test('guests reach us on Messenger, Facebook and email: no phone number and no WhatsApp on any public page', async () => {
  // Lloyd, 23 Dec 2026: no mobile numbers in public, they bring spam. Guests get the number in their own messages.
  for (const f of ['index.html', 'stay.html', 'booking-terms.html', 'privacy.html', '404.html', 'assets/js/site.js', 'assets/js/analytics.js']) {
    const x = (await readFile(new URL('../' + f, import.meta.url), 'utf8')).replace(/0956 ?011 ?5744/g, ''); /* the GCash account, shown only in the payment step */
    assert.doesNotMatch(x, /href="tel:|'tel:|"telephone"|wa\.me|whatsapp\.com|(?:\+63|\b0)\s?9\d{2}[ -]?\d{3}[ -]?\d{4}/, f);
  }
  assert.match(html, /https:\/\/www\.facebook\.com\/profile\.php\?id=61578158229299" target="_blank"/);
});

test('the deposit is never the price a search engine can quote, and the page never offers free early check-in', async () => {
  const terms = await readFile(new URL('../booking-terms.html', import.meta.url), 'utf8'), out = html.replace(/<section class="\{\{ panelC \}\}"[^>]*data-nosnippet[\s\S]*?<\/section>/, '');
  assert.notEqual(out, html); assert.doesNotMatch(out, /₱\s?800|&#x20B1;800/); assert.doesNotMatch(terms.replace(/<span data-nosnippet[^>]*>[^<]*<\/span>/g, ''), /(?:₱|&#x20B1;)\s?800/);
  assert.match(html, /"priceRange": "From ₱[\d,]+ a night/); assert.doesNotMatch(html + js, /free from 12 noon|12 noon is free|[Ee]arly check-in/);
});

test('the sitemap lists the public pages (it was emptied by mistake once)', async () => {
  const map = await readFile(new URL('../sitemap.xml', import.meta.url), 'utf8');
  for (const f of ['', 'booking-terms.html', 'privacy.html']) assert.ok(map.includes(`<loc>https://cascadereservations-del.github.io/Stay_At_CascadeGSC/${f}</loc>`), f || 'home');
});

test('the privacy notice names kinds of providers, not our systems, and still tells guests about automated tools and their rights', async () => {
  const p = await readFile(new URL('../privacy.html', import.meta.url), 'utf8'), body = p.slice(p.indexOf('<main'));
  assert.doesNotMatch(body, /supabase|n8n|openrouter|gemini|telegram|google (?:drive|calendar)|github|apps script|page-scoped|bucket|database/i);
  assert.match(body, /read the amount and reference on your payment receipt/); assert.match(body, /Data Privacy Act of 2012/); assert.match(body, /National Privacy Commission/); assert.match(body, /delete my data/);
  assert.match(body, /The host also gets a copy of each one in our private booking email/); assert.match(body, /We delete the host's email copy by hand/);
});

test('every direct communication route has a non-empty, full-domain destination', () => {
  assert.match(html, /https:\/\/www\.messenger\.com\/t\/699640026568720/);
  assert.doesNotMatch(html + js, /https:\/\/m\.me\//);
  assert.doesNotMatch(html, /href="#contact"\s+data-email=/);
  assert.match(html, /mailto:cascadereservations@gmail\.com\?subject=/);
});

test('privacy and terms are linked next to booking', () => {
  assert.match(html, /href="privacy\.html"/);
  assert.match(html, /href="booking-terms\.html"/);
});

test('same-origin Open Graph image is used', () => {
  assert.match(html, /property="og:image"[^>]+Stay_At_CascadeGSC\/og-image\.jpg/);
  assert.match(html, /name="twitter:image"[^>]+Stay_At_CascadeGSC\/og-image\.jpg/);
});

test('JSON-LD does not disclose a precise street address or coordinates', () => {
  assert.doesNotMatch(html, /"streetAddress"/);
  assert.doesNotMatch(html, /"geo"\s*:\s*{/);
});

test('parking copy matches the reconciled Airbnb fact (shared roadside, not "secured")', () => {
  assert.doesNotMatch(html, /secured parking/i);
});

test('does not fetch or scrape airbnb.com from client code', () => {
  assert.doesNotMatch(html, /fetch\(['"`][^'"`]*airbnb\.com/i);
});

test('SEO: no self-serving aggregateRating, FAQPage equals the visible FAQ word for word, the description is short and price-free', () => {
  const clean = (x) => x.replace(/<\/(?:p|li)>/g, ' ').replace(/<[^>]+>/g, '').replace(/&#x27;/g, "'").replace(/&amp;/g, '&').replace(/&quot;/g, '"').replace(/\s+/g, ' ').trim();
  const blocks = [...html.matchAll(/<script type="application\/ld\+json">([\s\S]*?)<\/script>/g)].map((m) => JSON.parse(m[1]));
  assert.ok(!html.includes('"aggregateRating"'));
  const faq = blocks.find((b) => b['@type'] === 'FAQPage');
  const visible = [...html.matchAll(/<div class="faq-item"><h4>([\s\S]*?)<\/h4><div class="faq-answer">([\s\S]*?)<\/div>/g)].map((m) => [clean(m[1]), clean(m[2])]);
  assert.deepEqual(faq.mainEntity.map((e) => [e.name, e.acceptedAnswer.text.replace(/\s+/g, ' ').trim()]), visible);
  const desc = html.match(/<meta name="description" content="([^"]*)"/)[1];
  assert.ok(desc.length <= 160); assert.doesNotMatch(desc, /[₱\d]/);
});

test('words outside the booking steps show no price or percentage (they change); the cancellation share is the one exception', () => {
  const tpl = html.slice(html.indexOf('<template id="tpl">'), html.indexOf('</template>')), booking = /<section class="\{\{ panelC \}\}"[\s\S]*?<\/section>/;
  assert.match(tpl, booking);
  const text = (html.slice(html.indexOf('<div class="pre">'), html.indexOf('<template')) + tpl.replace(booking, '')).replace(/<[^>]+>/g, ' ').replace(/we keep 50% of the stay/g, '');
  assert.doesNotMatch(text, /₱\s?\d|\b\d{1,3}\s?%/);
});

test('every guest quote is an exact piece of a real five-star review, with the right name and month', async () => {
  const { reviews, rating } = JSON.parse(await readFile(new URL('./fixtures/reviews-verified.json', import.meta.url), 'utf8'));
  const norm = (x) => x.replace(/\\n/g, ' ').replace(/[‘’]/g, "'").replace(/…|\.\.\./g, '').replace(/\s+/g, ' ').trim().replace(/\.$/, '').toLowerCase();
  const M = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
  const story = [...js.matchAll(/t: '“([^”]+)”', u: '([^']+)'/g)].map((m) => [m[1], m[2]]);
  const q = js.match(/sideQ: ([^\n]*?), sideW: ([^\n]*?), stay:/), side = [...q[1].matchAll(/“([^”]+)”/g)].map((m, i) => [m[1], [...q[2].matchAll(/'([A-Z][^']+)'/g)][i][1]]);
  assert.equal(story.length, 6); assert.equal(side.length, 3);
  for (const [quote, by] of [...story, ...side]) {
    const [who, when] = [by.slice(0, by.lastIndexOf(', ')), by.slice(by.lastIndexOf(', ') + 2)], [m, y] = when.split(' '), month = y + '-' + String(M.indexOf(m) + 1).padStart(2, '0');
    const hit = reviews.filter((r) => r.month === month && r.stars === 5 && norm(r.text).includes(norm(quote)) && (who === 'A returning guest' ? reviews.filter((x) => x.name === r.name).length > 1 : r.name === who));
    assert.ok(hit.length, `not in the dated reviews: "${quote}" by ${by}`);
  }
  assert.ok(js.includes(`const RATING = { score: ${rating.score}, count: ${rating.count}, seen: '${rating.verifiedOn}' }`)); assert.doesNotMatch(html, /\d Airbnb reviews/);
});

test('the Airbnb comparison is an estimate that hides itself when it is old', () => {
  assert.match(js, /const AIRBNB = \{ night: \d+, weekFactor: [\d.]+, seen: '\d{4}-\d{2}-\d{2}', days: \d+ \}/);
  assert.match(js, /span\(AIRBNB\.seen, t0\) <= AIRBNB\.days/); assert.match(js, /You save about|less than about/);
});

test('no reply-time promise, no em dash and no invented scarcity in the guest wording', () => {
  assert.doesNotMatch(html + js, /couple of hours|within an hour|only \d+ (nights?|dates?) left/i);
  const words = html.slice(html.indexOf('<body')).replace(/<[^>]+>/g, ' ') + [...js.matchAll(/'([^'\n]{12,})'/g)].map((m) => m[1]).join(' ');
  assert.doesNotMatch(words, /—/);
});

test('the Questions panel: five groups with a picture, short simple sentences, and no contractions', () => {
  const groups = [...html.matchAll(/<details class="qg" name="qg"><summary><b class="qi"><svg/g)]; assert.equal(groups.length, 5);
  const answers = [...html.matchAll(/<div class="faq-answer">([\s\S]*?)<\/div>/g)].map((m) => m[1].replace(/<\/(?:p|li)>/g, '. ').replace(/<[^>]+>/g, '').replace(/\.\. /g, '. ').replace(/\? \.|\?\. /g, '? '));
  assert.ok(answers.length <= 20);
  assert.doesNotMatch(html, /Why do I pay a deposit/);
  for (const a of answers) {
    assert.doesNotMatch(a, /\b(?:don|can|won|isn|aren|doesn)[’']t\b|[’'](?:re|ll|ve)\b/, a);
    for (const line of a.split(/(?<=[.?!])\s+(?=[A-Z])/)) assert.ok(line.split(/\s+/).length <= 30, `too long: ${line}`);
  }
});

test('quotes in the Questions panel are exact pieces of dated five-star reviews', async () => {
  const { reviews } = JSON.parse(await readFile(new URL('./fixtures/reviews-verified.json', import.meta.url), 'utf8'));
  const M = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'], flat = (x) => x.replace(/[’‘]/g, "'").replace(/^…/, '').replace(/\.$/, '').replace(/\s+/g, ' ').trim().toLowerCase();
  const quotes = [...html.matchAll(/<p class="qw">“([^”]+)”<small>(.+), (\w+) (\d{4})<\/small>/g)]; assert.equal(quotes.length, 3);
  for (const [, q, who, m, y] of quotes) assert.ok(reviews.some((r) => r.name === who && r.stars === 5 && r.month === `${y}-${String(M.indexOf(m) + 1).padStart(2, '0')}` && flat(r.text).includes(flat(q))), q);
});

test('visitor analytics load only after a yes, never on the private booking page', async () => {
  const stay = await readFile(new URL('../stay.html', import.meta.url), 'utf8'), privacy = await readFile(new URL('../privacy.html', import.meta.url), 'utf8');
  assert.doesNotMatch(stay, /clarity/i); assert.doesNotMatch(html, /clarity\.ms/); assert.match(js, /else if \(v\) this\.clarity\(\)/); assert.match(js, /if \(v\) this\.clarity\(\)/);
  assert.match(js, /ad_Storage: 'denied'/); assert.match(html, /aria-label="Reserve" data-clarity-mask="true"/); assert.match(privacy, /Microsoft Clarity/);
});

test('the greeting: the right words for the day, the weather and the hour, one short line each', () => {
  const src = js.slice(js.indexOf('const DAYS = ['), js.indexOf('const track =')), hello = new Function(src + ';return helloNow')();
  const at = (t, k) => hello(new Date(t + ':00Z'), { k }).t;
  assert.equal(at('2026-12-25T10:00', 'rain'), 'Maligayang Pasko po.'); assert.equal(at('2027-01-01T00:00', ''), 'Masaganang Bagong Taon po.'); assert.equal(at('2026-12-23T07:28', 'fair'), 'Simbang Gabi? Kape po muna.');
  assert.equal(at('2027-03-28T09:00', ''), 'Maligayang Pasko ng Pagkabuhay.'); assert.equal(at('2028-04-14T09:00', ''), 'Mapayapang Semana Santa po.'); assert.equal(at('2027-05-09T09:00', ''), 'Para kay Nanay ang araw na ito.'); assert.equal(at('2027-06-20T09:00', ''), 'Para kay Tatay ang araw na ito.');
  assert.equal(at('2027-07-08T14:00', 'rain'), 'Umuulan po sa GenSan. Kape muna.'); assert.equal(at('2027-07-08T14:00', 'hot'), 'Mainit po sa labas. Malamig dito.'); assert.match(at('2027-07-08T08:00', ''), /^Magandang umaga/); assert.equal(at('2027-07-08T23:00', ''), 'Gising pa po kayo? Pahinga na.');
  for (let d = Date.UTC(2027, 0, 1); d < Date.UTC(2028, 0, 1); d += 36e5) for (const k of ['', 'rain', 'hot', 'grey']) { const h = hello(new Date(d), { k }); assert.ok(h.t.length <= 34, h.t); assert.ok(js.includes('\n  ' + h.i + ": 'M"), h.i); }
});
