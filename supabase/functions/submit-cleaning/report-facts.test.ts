// deno test --no-check submit-cleaning/report-facts.test.ts
// Report email upgrade: the figures Code.gs prints. Worked example = Honey's 16 Dec 2026 report (1 night, 18 kWh, 0.298 m3).
import { assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { billingFrom, buildReportFacts, meterPhotoUrls, photoCheck, rateFor, stayCosts, storagePath } from './report-facts.ts';

const RATES = [
  { rate_month: '2026-10-01', php_per_kwh: 12.6406 },
  { rate_month: '2026-11-01', php_per_kwh: '12.0508' },
  { rate_month: '2027-01-01', php_per_kwh: 10.7775 },
];

Deno.test('storagePath: public and signed URLs, anything else null', () => {
  const base = 'https://x.supabase.co/storage/v1/object';
  assertEquals(storagePath(`${base}/public/cleaning-photos/p1/u1/m%201.jpg`, 'cleaning-photos'), 'p1/u1/m 1.jpg');
  assertEquals(storagePath(`${base}/sign/cleaning-photos/p1/u1/a.jpg?token=abc`, 'cleaning-photos'), 'p1/u1/a.jpg');
  assertEquals(storagePath(`${base}/public/other/p1/a.jpg`, 'cleaning-photos'), null);
  assertEquals(storagePath(null, 'cleaning-photos'), null);
});

Deno.test('meterPhotoUrls: meta names the meter by fileId, else electric then water', () => {
  const ph = [{ url: 'u-w', fileId: 'w' }, { url: 'u-e', fileId: 'e' }];
  assertEquals(meterPhotoUrls(ph, [{ fileId: 'e', meter: 'electric' }, { fileId: 'w', meter: 'water' }]), { electric: 'u-e', water: 'u-w' });
  assertEquals(meterPhotoUrls(ph, null), { electric: 'u-w', water: 'u-e' });
  assertEquals(meterPhotoUrls(undefined, null), { electric: null, water: null });
});

Deno.test('photoCheck: the sweep rules (confidence, tolerance, decimal point)', () => {
  const r = (reading: number | null, confidence = 0.9, is_meter = true) => ({ is_meter, meter_type: 'x', reading, confidence, note: '' });
  assertEquals(photoCheck(r(5006), 5006, 'electric'), { status: 'match', reading: 5006 });
  assertEquals(photoCheck(r(96636), 96.636, 'water').status, 'match');      // digits right, point dropped
  assertEquals(photoCheck(r(5060), 5006, 'electric'), { status: 'mismatch', reading: 5060 });
  assertEquals(photoCheck(r(5006, 0.2), 5006, 'electric').status, 'unreadable');
  assertEquals(photoCheck({ pending: true }, 5006, 'electric').status, 'pending');
  assertEquals(photoCheck(null, 5006, 'electric').status, 'pending');
});

Deno.test('rateFor: the month the stay ends in, else the newest earlier month', () => {
  assertEquals(rateFor(RATES, '2026-12-16'), { phpPerKwh: 12.0508, rateMonth: '2026-11' });
  assertEquals(rateFor(RATES, '2026-11-02'), { phpPerKwh: 12.0508, rateMonth: '2026-11' });
  assertEquals(rateFor(RATES, '2026-09-30'), null);
  assertEquals(rateFor(null, '2026-12-16'), null);
});

Deno.test('stayCosts: the 16 Dec example', () => {
  const c = stayCosts(18, 0.298, 1, '2026-12-16', { phpPerKwh: 12.0508, rateMonth: '2026-11' }, billingFrom(null))!;
  assertEquals(c.electric, { phpPerKwh: 12.0508, rateMonth: '2026-11', php: 216.91 });
  assertEquals(c.water!.nightMinPhp, 6.84);
  assertEquals(c.water!.allowanceM3, 0.323);
  assertEquals(c.water!.extraM3, 0);
  assertEquals(c.water!.php, 6.84);
  assertEquals(c.subtotal, 223.75);
  assertEquals(c.perNight, 223.75);
});

Deno.test('stayCosts: water above the allowance pays the first tier; no nights or no date, no costs', () => {
  const c = stayCosts(40, 2.0, 2, '2026-11-20', null, billingFrom(null))!;
  assertEquals(c.electric, null);
  assertEquals(c.water!.allowanceM3, 0.667);              // 10 m3 / 30 days x 2 nights
  assertEquals(c.water!.php, 44.87);                      // 7.07 x 2 + 1.333 m3 x 23.05
  assertEquals(c.subtotal, null);
  assertEquals(stayCosts(18, 0.3, 0, '2026-12-16', null, billingFrom(null)), null);
  assertEquals(stayCosts(18, 0.3, 1, null, null, billingFrom(null)), null);
});

Deno.test('billingFrom: stored keys win, bad ones fall back', () => {
  assertEquals(billingFrom({ water: { min_php: 250, min_m3: 10, tiers: [{ upto: null, php: 30 }] } }).minPhp, 250);
  assertEquals(billingFrom({ water: { min_php: 'x', tiers: 'no' } }).minPhp, 212);
  assertEquals(billingFrom({ water: { tiers: 'no' } }).tiers[0].php, 23.05);
});

Deno.test('buildReportFacts: a meter that went backwards gets no costs; mid-stay has no nights', () => {
  const base = {
    checkin: '2026-12-15', checkout: '2026-12-16', nights: 1, isMidStay: false, elecTyped: 5006, waterTyped: 96.636,
    prevElec: 4988, prevWater: 96.338, deltaKwh: 18, deltaM3: 0.298, kwhPerNight: 18, m3PerNight: 0.298, orderMsg: null,
    elecCached: null, waterCached: null, rateRows: RATES, billingCfg: null, costDay: '2026-12-16',
  };
  assertEquals(buildReportFacts(base).costs!.subtotal, 223.75);
  assertEquals(buildReportFacts({ ...base, orderMsg: 'electric lower than the stay before' }).costs, null);
  const mid = buildReportFacts({ ...base, isMidStay: true });
  assertEquals(mid.stay.nights, 0);
  assertEquals(mid.costs, null);
});

Deno.test('meterPhotoUrls: a photo named by meta wins even when it comes second', () => {
  const u = meterPhotoUrls([{ fileId: 'w', url: 'W' }, { fileId: 'e', url: 'E' }], [{ fileId: 'e', meter: 'electric' }]);
  assertEquals(u, { electric: 'E', water: 'W' });
});

Deno.test('the Apps Script request starts before the response, not inside a background promise (Dec 23)', () => {
  const src = Deno.readTextFileSync(new URL('./index.ts', import.meta.url));
  const block = src.slice(src.indexOf("const GAS_URL = Deno.env.get('GAS_SCRIPT_URL');"), src.indexOf("return json({ ok: true, status: 'success'"));
  assertEquals(/const verified = await Promise\.race\(\[\s*factsWork,/.test(block), true, 'the facts are awaited in the handler');
  assertEquals(/const gasWork = fetch\(GAS_URL, \{/.test(block), true, 'the fetch is issued directly');
  assertEquals(/\.then\(\(verified\) => fetch\(GAS_URL/.test(block), false, 'no fetch deferred behind the facts promise');
  assertEquals(block.indexOf('const verified = await') < block.indexOf('const gasWork = fetch(GAS_URL'), true);
});
