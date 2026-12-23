// deno test --allow-read submit-booking/status-link.test.ts
// SPEC-42 s6: submit-booking mints the status token after the request exists, returns the link to the guest only (the response
// and, since v20, the guest's acknowledgement e-mail), and never puts it in a Telegram card.
import { assert } from 'https://deno.land/std@0.224.0/assert/mod.ts';
const src = await Deno.readTextFile(new URL('./index.ts', import.meta.url));

Deno.test('the token is minted after the inquiry insert and a failure never fails the booking', () => {
  const insert = src.indexOf(".from('booking_inquiries').insert("), mint = src.indexOf('mintStatusToken(');
  assert(insert > 0 && mint > insert, 'mint comes after the booking exists');
  assert(/mintStatusToken\([\s\S]{0,260}\.catch\(\(\) => null\)/.test(src), 'a mint failure is swallowed (no link, booking still created)');
});

Deno.test('status_url goes to the guest only: the response and the acknowledgement e-mail, never Telegram or a log', () => {
  assert(/const statusUrl = statusToken \? STATUS_PAGE \+ statusToken : null;/.test(src) && /status_url:\s+statusUrl,/.test(src), 'response carries status_url');
  const notify = src.indexOf('async function notifyTelegram'), relay = src.indexOf('async function sendEmailRelay'), end = src.indexOf('async function savePeople');
  assert(notify > 0 && relay > notify && end > relay, 'found the two senders');
  assert(!/statusUrl|statusToken|STATUS_PAGE/.test(src.slice(notify, relay)), 'the link never reaches Telegram');
  assert(/action:\s+'ackEmail'[\s\S]*status_url:\s+statusUrl \?\? ''/.test(src.slice(relay, end)), 'the guest acknowledgement carries it');
  assert(!/console\.(log|error|warn)\([^)]*status(Token|Url)/.test(src), 'the token is never logged');
});

Deno.test('the link keeps the token in the fragment', () => {
  assert(src.includes("stay.html#t='"), 'fragment, never a query string');
});
