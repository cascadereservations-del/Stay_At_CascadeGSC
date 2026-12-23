// deno test airbnb-email-sync/rating.test.ts (invented names)
import { assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { addReview, type Rating, START, starsOf } from './rating.ts';

Deno.test('the stars come from the subject; other review e-mails are not counted', () => {
  assertEquals(['Ana left a 5-star review!', 'Ana Lee left a 4-star review', 'Ana wrote you a review', 'Write a review for Ana', 'Ana left a 9-star review'].map(starsOf), [5, 4, null, null, null]);
});
Deno.test('one e-mail adds one review; the same e-mail twice or an old one adds none', () => {
  const a = addReview(null, 'Ana left a 5-star review!', '2026-12-24T01:00:00Z')!;
  assertEquals([a.score, a.count, a.sum], [4.97, 71, 353]);
  assertEquals(addReview(a, 'Ana left a 5-star review!', '2026-12-24T01:00:00Z'), null);
  assertEquals(addReview(a, 'Old left a 5-star review!', '2026-12-20T23:56:38Z'), null);
  const b = addReview(a, 'Ben left a 1-star review', '2026-12-25T01:00:00Z')!;
  assertEquals([b.score, b.count], [4.92, 72]);
});
Deno.test('a broken stored value starts again from the listing figure; the start figure agrees with itself', () => {
  assertEquals(addReview({ count: 'x' } as unknown as Rating, 'Ana left a 5-star review!', '2026-12-24T01:00:00Z')!.count, 71);
  assertEquals(Math.round((START.sum / START.count) * 100) / 100, START.score);
});
Deno.test('after 200 reviews the list is short and none can be counted twice', () => {
  let r: Rating | null = null; const day = (i: number) => new Date(Date.UTC(2027, 0, 1 + i)).toISOString();
  for (let i = 0; i < 200; i++) r = addReview(r, 'Ana left a 5-star review!', day(i))!;
  assertEquals([r!.count, r!.seen.length], [270, 60]);
  for (let i = 0; i < 200; i++) assertEquals(addReview(r, 'Ana left a 5-star review!', day(i)), null);
});
