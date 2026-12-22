// deno test --no-check staff-users/roles.test.ts
import { assertEquals } from 'https://deno.land/std@0.224.0/assert/mod.ts';
import { manageGate, nameOnlyUpdate, normRole, registeredName, roleAllowed, roleChanged, ROLES } from './roles.ts';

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

Deno.test('r6: a name-only update reaches an owner account (by an owner) and your own account; nothing else does', () => {
  assertEquals(nameOnlyUpdate({ name: ' Zz Owner ' }), true);
  assertEquals(nameOnlyUpdate({ name: 'Zz', password: 'secret123' }), false);
  assertEquals(nameOnlyUpdate({ name: 'Zz', role: 'admin' }), false);
  assertEquals(nameOnlyUpdate({ name: 'Zz', note: '' }), false);
  assertEquals(nameOnlyUpdate({ name: '  ' }), false);
  const g = (self: boolean, actorIsOwner: boolean, targetRole: string, action: string, nameOnly: boolean) => manageGate({ self, actorIsOwner, targetRole, action, nameOnly });
  assertEquals(g(true, true, 'owner', 'update', true), null);
  assertEquals(g(true, false, 'admin', 'update', true), null);
  assertEquals(g(true, true, 'owner', 'update', false), 'self_management_denied');
  assertEquals(g(true, true, 'owner', 'disable', true), 'self_management_denied');
  assertEquals(g(false, true, 'owner', 'update', true), null);
  assertEquals(g(false, false, 'owner', 'update', true), 'owner_protected');
  assertEquals(g(false, true, 'owner', 'update', false), 'owner_protected');
  assertEquals(g(false, true, 'owner', 'disable', true), 'owner_protected');
  assertEquals(g(false, false, 'admin', 'update', true), 'owner_only');
  assertEquals(g(false, false, 'cleaner', 'update', false), null);
});
