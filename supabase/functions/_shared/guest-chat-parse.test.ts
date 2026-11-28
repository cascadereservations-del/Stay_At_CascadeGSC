// deno test --no-check --no-lock supabase/functions/_shared/guest-chat-parse.test.ts
import { assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { chatFacts, parseBirthday, parseCity, parseEmail, parsePhone } from './guest-chat-parse.ts';
import * as booking from '../messenger-concierge/booking.ts';

const NOW = new Date('2026-11-29T00:00:00Z');

Deno.test('parsePhone and parseEmail keep the moved behaviour, and booking.ts re-exports the same functions', () => {
  assertEquals(parsePhone('call 0917 123 4567'), '09171234567');
  assertEquals(parsePhone('+63 917-123-4567'), '09171234567');
  assertEquals(parsePhone('no number'), null);
  assertEquals(parseEmail('mail Me@Example.COM please'), 'me@example.com');
  assertEquals(parseEmail('nothing'), null);
  assertEquals(booking.parsePhone, parsePhone);
  assertEquals(booking.parseEmail, parseEmail);
});

Deno.test('parseBirthday: month name, day-first, ISO and unambiguous numeric forms', () => {
  assertEquals(parseBirthday('my birthday is March 5, 1990', NOW), '1990-03-05');
  assertEquals(parseBirthday('My Birthday: 5 March 1990', NOW), '1990-03-05');
  assertEquals(parseBirthday('my bday sept 21 1985', NOW), '1985-09-21');
  assertEquals(parseBirthday('dob 1990-03-05', NOW), '1990-03-05');
  assertEquals(parseBirthday('I was born on 25/03/1990', NOW), '1990-03-25');
  assertEquals(parseBirthday('my birthday 03/25/1990', NOW), '1990-03-25');
});

Deno.test('parseBirthday: only the guest own birthday, a plausible age', () => {
  assertEquals(parseBirthday('birthday trip! check in Nov 20, 2026', NOW), null);
  assertEquals(parseBirthday("my wife's birthday, she was born March 5, 1990", NOW), null);
  assertEquals(parseBirthday('my son was born on 2019-03-05', NOW), null);
  assertEquals(parseBirthday("my wife's DOB: 1990-03-05", NOW), null);
  assertEquals(parseBirthday('my birthday is March 5, 2012', NOW), null); // under 16
  assertEquals(parseBirthday('my birthday is March 5, 1920', NOW), null); // over 100
  assertEquals(parseBirthday('Date of birth: 2008-03-05', NOW), '2008-03-05'); // 18
  assertEquals(parseBirthday('DOB 12/25/1985', NOW), '1985-12-25');
  assertEquals(parseBirthday('I was born on 1990-03-05', NOW), '1990-03-05');
});

Deno.test('parseBirthday refuses: no birthday word, no year, ambiguous numeric, impossible, future', () => {
  assertEquals(parseBirthday('we arrive March 5, 2027', NOW), null);
  assertEquals(parseBirthday('my birthday is March 5', NOW), null);
  assertEquals(parseBirthday('my birthday 05/03/1990', NOW), null);
  assertEquals(parseBirthday('my birthday 31 Feb 1990', NOW), null);
  assertEquals(parseBirthday('my birthday Dec 1, 2027', NOW), null);
  assertEquals(parseBirthday('my birthday Jan 1, 1850', NOW), null);
});

Deno.test('parseCity: cities the guest named', () => {
  assertEquals(parseCity("I'm from Davao"), 'Davao');
  assertEquals(parseCity('we are from manila and want to book'), 'Manila');
  assertEquals(parseCity('I live in Quezon City, Metro Manila'), 'Quezon City, Metro Manila');
  assertEquals(parseCity('taga-Cagayan de Oro po kami'), 'Cagayan de Oro');
  assertEquals(parseCity('city: General Santos'), 'General Santos');
  assertEquals(parseCity('based in cebu for work'), 'Cebu');
});

Deno.test('parseCity: barangay names that are also municipalities (R-1)', () => {
assertEquals(parseCity("I'm from Bagumbayan, Quezon City"), 'Quezon City');
assertEquals(parseCity("I'm from San Jose"), null);
assertEquals(parseCity("I'm from Santo Nino"), null);
assertEquals(parseCity("I'm from Esperanza"), null);
assertEquals(parseCity("I'm from San Jose City"), 'San Jose City');
assertEquals(parseCity("I'm from San Jose, Occidental Mindoro"), 'San Jose, Occidental Mindoro');
assertEquals(parseCity("I'm from Davao City"), 'Davao City');
assertEquals(parseCity('taga Koronadal ko'), 'Koronadal');
});

Deno.test('parseCity: only known places; village, condo and estate names are never a city', () => {
  assertEquals(parseCity('I live in Camella Homes Lagao'), null);
  assertEquals(parseCity("I'm from Mabuhay Heights"), null);
  assertEquals(parseCity('I am from Avida Residences Tower'), null);
  assertEquals(parseCity('I live in Greenfield Villas'), null);
  assertEquals(parseCity("I'm from Sampaguita"), null); // not on the list
  assertEquals(parseCity("I'm from Davao City"), 'Davao City');
  assertEquals(parseCity('taga Koronadal ko'), 'Koronadal');
  assertEquals(parseCity("I'm from Singapore"), 'Singapore');
  assertEquals(parseCity("I'm from Gen. Santos City"), 'Gen Santos City');
  assertEquals(parseCity('taga Santo Niño'), null); // R-1: a barangay name as well as a municipality, so never returned bare
  assertEquals(parseCity('I live in Quezon City, Sampaguita Village'), null);
});

Deno.test('parseCity never returns an address', () => {
  assertEquals(parseCity('I live in Blk 5 Lot 3 Mabini St Davao'), null);
  assertEquals(parseCity('we live in Mabini Street Davao City'), null);
  assertEquals(parseCity('I live in 123 Rizal Avenue'), null);
  assertEquals(parseCity('living in Brgy San Jose'), null);
  assertEquals(parseCity('I am from the airport'), null);
  assertEquals(parseCity("we're from 3pm"), null);
  assertEquals(parseCity("I'm from Oct 26"), null);
  assertEquals(parseCity('city: Davao 8000'), null); // a digit right after the place reads as an address
  assertEquals(parseCity('hello there'), null);
});

Deno.test('chatFacts: flow slots first, newest guest line wins, only guest text is read', () => {
  const f = chatFacts(['hi', 'my number 0917 000 1111', "we're from Iloilo", 'my birthday: Jan 2, 1991', 'actually 0918 222 3333'], { phone: '0905 111 2222', email: 'A@B.CO' }, NOW);
  assertEquals(f, { phone: '09051112222', email: 'a@b.co', birthday: '1991-01-02', city: 'Iloilo' });
  assertEquals(chatFacts([], null, NOW), {});
  assertEquals(chatFacts(['call 0918 222 3333'], null, NOW), { phone: '09182223333' });
});
