// deno test --no-check staff-users/roles.test.ts
import { assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { normRole, registeredName, roleAllowed, roleChanged, ROLES } from './roles.ts';

Deno.test('r5: supplies is a role and laundry (its old word) is still accepted', () => {
  assertEquals(roleAllowed('supplies'), true);
  assertEquals(roleAllowed('laundry'), true);
  assertEquals(roleAllowed('owner'), false); // the owner is never made here
  assertEquals(roleAllowed('superuser'), false);
  assertEquals(ROLES.includes('cleaner'), true);
});

Deno.test('r5: laundry is stored as supplies; other roles unchanged', () => {
  assertEquals(normRole('laundry'), 'supplies');
  assertEquals(normRole('supplies'), 'supplies');
  assertEquals(normRole('cleaner'), 'cleaner');
});

Deno.test('r5: laundry -> supplies is not a role change (no session revoke); cleaner -> supplies is', () => {
  assertEquals(roleChanged('laundry', 'supplies'), false);
  assertEquals(roleChanged('supplies', 'laundry'), false);
  assertEquals(roleChanged('cleaner', 'supplies'), true);
});

Deno.test('registered name: app_metadata first, then user_metadata, else null (never the e-mail or a role word)', () => {
  assertEquals(registeredName({ display_name: '  Zz Supplies ' }, { display_name: 'Zz Other' }), 'Zz Supplies');
  assertEquals(registeredName({}, { display_name: 'Zz User Meta' }), 'Zz User Meta');
  assertEquals(registeredName({ display_name: '  ' }, undefined), null);
  assertEquals(registeredName(undefined, undefined), null);
});
