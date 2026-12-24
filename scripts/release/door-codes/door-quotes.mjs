// door-quotes.mjs (copy of pricing-part-two/pricing-quotes.mjs): read-only. Asks the public price address the booking site uses for sample stays and prints one line each; run it before and after, then compare.
//   node door-quotes.mjs > before.txt      node door-quotes.mjs > after.txt
// Dates count from today in Manila, so run both on the same day.
const U = 'https://qkgfhsdppslwunarczeq.supabase.co/functions/v1/rate-card';
const today = new Date(Date.now() + 8 * 3600e3).toISOString().slice(0, 10);
const add = (n) => { const d = new Date(today + 'T00:00:00Z'); d.setUTCDate(d.getUTCDate() + n); return d.toISOString().slice(0, 10); };
let bad = 0;
const get = async (q) => { const r = await fetch(U + q, { headers: { 'cache-control': 'no-cache' } }); if (!r.ok) { bad++; return {}; } return r.json(); };
const c = await get('');
console.log(`card base ${c.card?.base} tiers ${JSON.stringify(c.card?.tiers)} deposit ${c.security_deposit}`);
for (const at of [0, 3, 10, 19, 40, 75, 130, 200]) for (const n of [1, 2, 3, 5, 7, 10, 14, 21, 27, 28]) {
  const a = add(at), b = add(at + n), j = await get(`?checkin=${a}&checkout=${b}`);
  console.log(`${a} ${b} total ${j.quote?.total ?? '-'} each ${(j.quote?.nights ?? []).map?.((x) => x.rate).join(',') ?? j.quote?.nights} deposit ${j.security_deposit} long ${j.long_stay} offers ${(j.offers ?? []).length}`);
}
if (bad) { console.error(`${bad} addresses did not answer`); process.exit(1); }
