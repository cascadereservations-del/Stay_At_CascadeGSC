import { assertEquals } from 'jsr:@std/assert@1';
import { checkGuestPick, effectiveTime, extraHours, houseTimes, parseAirbnbTime, stayTimeFee, timeLabel, type StayWindow } from './stay-times.ts';

const W: StayWindow = {
  early_open: true, late_open: true, earliest_in: '12:00:00', latest_out: '14:00:00', check_in: '14:00:00', check_out: '12:00:00',
  early_max_hours: 2, late_max_hours: 2, early_fee_per_hour: 100, late_fee_per_hour: 200,
};
const H = { check_in: '14:00', check_out: '12:00' };

Deno.test('houseTimes falls back per key', () => {
  assertEquals(houseTimes({ check_in: '15:00', check_out: 'x' }), { check_in: '15:00', check_out: '12:00' });
  assertEquals(houseTimes(null), H);
});

Deno.test('effectiveTime prefers the stay time', () => {
  assertEquals(effectiveTime('13:00:00', '14:00'), '13:00');
  assertEquals(effectiveTime(null, '14:00'), '14:00');
});

Deno.test('extraHours and timeLabel', () => {
  assertEquals(extraHours('12:00', H, 'early'), 2);
  assertEquals(extraHours('12:30:00', H, 'early'), 1.5);
  assertEquals(extraHours('15:00', H, 'early'), 0);
  assertEquals(extraHours('13:00', H, 'late'), 1);
  assertEquals(timeLabel('13:00:00', H, 'arrival'), 'early');
  assertEquals(timeLabel('14:00:00', H, 'arrival'), null);
  assertEquals(timeLabel('14:00:00', H, 'departure'), 'late');
});

Deno.test('parseAirbnbTime reads the mail formats', () => {
  assertEquals(parseAirbnbTime('2:00 PM'), '14:00');
  assertEquals(parseAirbnbTime('11:00 AM'), '11:00');
  assertEquals(parseAirbnbTime('12:00 PM'), '12:00');
  assertEquals(parseAirbnbTime('12:30 AM'), '00:30');
  assertEquals(parseAirbnbTime('3 pm'), '15:00');
  assertEquals(parseAirbnbTime('Noon'), '12:00');
  assertEquals(parseAirbnbTime('14:00'), '14:00');
  assertEquals(parseAirbnbTime('Flexible'), null);
  assertEquals(parseAirbnbTime('13:00 PM'), null);
  assertEquals(parseAirbnbTime(''), null);
});

Deno.test('checkGuestPick: empty and house times are no change', () => {
  assertEquals(checkGuestPick(undefined, '', W), { ok: true, arrive: null, leave: null });
  assertEquals(checkGuestPick('14:00', '12:00', W), { ok: true, arrive: null, leave: null });
});

Deno.test('checkGuestPick: within the caps', () => {
  assertEquals(checkGuestPick('12:00', '13:00', W), { ok: true, arrive: '12:00', leave: '13:00' });
});

Deno.test('checkGuestPick: refusals', () => {
  assertEquals(checkGuestPick('12:30', null, W).ok, false);
  assertEquals((checkGuestPick('11:00', null, W) as { field: string }).field, 'arrive_time');
  assertEquals((checkGuestPick('15:00', null, W) as { field: string }).field, 'arrive_time');
  assertEquals((checkGuestPick(null, '15:00', W) as { field: string }).field, 'leave_time');
  assertEquals((checkGuestPick(null, '11:00', W) as { field: string }).field, 'leave_time');
  assertEquals((checkGuestPick('13:00', null, { ...W, early_open: false }) as { field: string }).field, 'arrive_time');
  assertEquals((checkGuestPick(null, '13:00', { ...W, late_open: false }) as { field: string }).field, 'leave_time');
});

Deno.test('stayTimeFee matches the fee lines', () => {
  assertEquals(stayTimeFee('12:00', '13:00', W), { early_hours: 2, late_hours: 1, early_fee: 200, late_fee: 200, total: 400 });
  assertEquals(stayTimeFee(null, null, W).total, 0);
});

Deno.test('checkoutText: own late time is marked, else the house time', async () => {
  const { checkoutText } = await import('./stay-times.ts');
  assertEquals(checkoutText('13:00:00', H), '1:00 PM (late check-out)');
  assertEquals(checkoutText(null, H), '12:00 PM');
  assertEquals(checkoutText('11:00', H), '11:00 AM');
});

Deno.test('loadCheckoutText reads the row and falls back on failure', async () => {
  const { loadCheckoutText } = await import('./stay-times.ts');
  const q = (data: unknown) => {
    const chain: Record<string, unknown> = {};
    for (const k of ['select', 'eq', 'in', 'limit']) chain[k] = () => chain;
    chain.maybeSingle = () => Promise.resolve({ data });
    chain.then = (r: (v: unknown) => unknown) => Promise.resolve({ data }).then(r);
    return chain;
  };
  const db = { from: (t: string) => t === 'app_settings' ? q({ value: { check_in: '14:00', check_out: '11:00' } }) : q([{ checkout_time: '13:00:00' }]) };
  assertEquals(await loadCheckoutText(db, 'p', '2027-01-20'), '1:00 PM (late check-out)');
  const broken = { from: () => { throw new Error('down'); } };
  assertEquals(await loadCheckoutText(broken, 'p', '2027-01-20'), '12:00 PM');
});
