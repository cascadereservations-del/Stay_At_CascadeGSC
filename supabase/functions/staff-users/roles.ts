// staff-users: the role rules, pure (r5 supplies rename, owner 2026-12-21: "rename laundry (word and function) to supplies").
// 'supplies' is the role; 'laundry' is its old value and the same role until a later cleanup. A role given as laundry is stored as supplies.
export const ROLES: readonly string[] = ['admin', 'finance', 'inspector', 'cleaner', 'maintenance', 'supplies', 'laundry'];

/** The value to store for a role given by the app: laundry -> supplies, anything else unchanged. */
export function normRole(role: string): string {
  return role === 'laundry' ? 'supplies' : role;
}

/** true when the role may be given (supplies or its old word laundry included). */
export const roleAllowed = (role: string): boolean => ROLES.includes(role);

/** A role change counts only when the role itself changes: laundry -> supplies is the same role (no session revoke). */
export const roleChanged = (before: string, after: string): boolean => normRole(before) !== normRole(after);

/** The registered display name of an account (app_metadata first, then user_metadata), or null. Never a role word, never the e-mail. */
export function registeredName(app: Record<string, unknown> | undefined, user: Record<string, unknown> | undefined): string | null {
  for (const m of [app, user]) {
    const n = m?.display_name;
    if (typeof n === 'string' && n.trim()) return n.trim();
  }
  return null;
}

// r6 (owner 2026-12-22: "why is it always shows add a name for this account?"): an owner account, or your own account, can be given a
// display name. Only a name-only update is let through; every other change to an owner or to yourself is refused as before.
export function nameOnlyUpdate(body: Record<string, unknown>): boolean {
  const name = typeof body.name === 'string' ? body.name.trim() : '';
  return !!name && !(typeof body.password === 'string' && body.password) && !(typeof body.role === 'string' && body.role) && typeof body.note !== 'string';
}
export function manageGate(o: { self: boolean; actorIsOwner: boolean; targetRole: string; action: string; nameOnly: boolean }): string | null {
  const nameEdit = o.action === 'update' && o.nameOnly;
  if (o.self) return nameEdit ? null : 'self_management_denied';
  if (o.targetRole === 'owner') return nameEdit && o.actorIsOwner ? null : 'owner_protected';
  if (o.targetRole === 'admin' && !o.actorIsOwner) return 'owner_only';
  return null;
}
