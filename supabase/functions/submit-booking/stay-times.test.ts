// deno test --allow-read submit-booking/stay-times.test.ts
// stay_times_fees_20270117: the early / late picks are checked before anything is written, stored on the request, and the fee is
// added to the amount due to confirm (deposit_amount) while total_amount stays the stay alone (the confirm hook adds the fee lines).
import { assert } from 'jsr:@std/assert@1';
const src = await Deno.readTextFile(new URL('./index.ts', import.meta.url));

Deno.test('the picks are checked after availability and before the calendar hold', () => {
  const avail = src.indexOf("rpc('check_availability'"), win = src.indexOf('loadStayWindow(db,'), hold = src.indexOf(".from('calendar_events').insert(");
  assert(avail > 0 && win > avail && hold > win, 'availability, then the window, then the hold');
  assert(/stay_time_unavailable', field: pick\.field/.test(src), 'a pick outside the window is refused with its field');
  assert(/invalid_arrive_time/.test(src) && /invalid_leave_time/.test(src), 'a pick that is not a whole hour is refused');
});

Deno.test('the times go on the request and the fee on the amount due', () => {
  const ins = src.slice(src.indexOf(".from('booking_inquiries').insert("), src.indexOf(".select('id').single()"));
  assert(/total_amount:\s+totalAmount,/.test(ins), 'total_amount is the stay alone');
  assert(/deposit_amount:\s+dueAmount,/.test(ins), 'deposit_amount carries the fee');
  assert(/requested_checkin_time:\s+arriveTime/.test(ins) && /requested_checkout_time:\s+leaveTime/.test(ins), 'both times are stored');
  assert(/const dueAmount\s+= depositAmount \+ stayFee\.total/.test(src), 'due = deposit + fee');
});
