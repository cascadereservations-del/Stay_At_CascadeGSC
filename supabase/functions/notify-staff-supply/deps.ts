// s136: the database side of notify-staff-supply, behind a small interface so a test can assert the exact table, RPC names and argument keys.
// The service role reads supply_reminders (select, update granted by the s136 migration), inventory_items and inventory_shopping_list.
// s137: staff_push_role_recipients_v1 for the item request and day-before ask rows; the s137 columns are read when the database has them.
import { alertsLive } from '../_shared/alert-levels.ts';
import type { ReminderRow, Sub, SupplyDeps } from './supply.ts';

// deno-lint-ignore no-explicit-any
export type DbLike = { rpc: (fn: string, args?: Record<string, unknown>) => PromiseLike<{ data: any; error: { code?: string } | null }>; from: (t: string) => any };

export const BASE_COLS = 'id,property_id,item_id,kind,ref,created_at,push_due_at,pushed_at';
export const S137_COLS = 'audience_roles,to_user,skip_user,push_title,push_body';

export function makeDeps(db: DbLike, push: SupplyDeps['push'], nowMs: () => number): SupplyDeps {
  const names = async (table: string, col: string, ids: string[]): Promise<Record<string, string> | null> => {
    const { data, error } = await db.from(table).select(`id,${col}`).in('id', ids);
    if (error) { console.error(`${table} read failed:`, error.code); return null; }
    const out: Record<string, string> = {};
    for (const r of (data ?? []) as Array<Record<string, unknown>>) if (typeof r[col] === 'string') out[String(r.id).toLowerCase()] = r[col] as string;
    return out;
  };
  return {
    nowMs,
    reminders: async (ids) => {
      // s137 columns first; a database without them yet (42703 undefined column) is read with the s136 columns, so the release order does not matter
      let { data, error } = await db.from('supply_reminders').select(`${BASE_COLS},${S137_COLS}`).in('id', ids);
      if (error && error.code === '42703') ({ data, error } = await db.from('supply_reminders').select(BASE_COLS).in('id', ids));
      if (error) { console.error('supply_reminders read failed:', error.code); return null; }
      return (data ?? []) as ReminderRow[];
    },
    itemNames: (ids) => names('inventory_items', 'name', ids),
    shoppingNames: (ids) => names('inventory_shopping_list', 'item_name', ids),
    recipients: async () => {
      const { data, error } = await db.rpc('staff_push_inbox_recipients_v1');
      if (error) { console.error('staff_push_inbox_recipients_v1 failed:', error.code); return null; }
      return (data ?? []) as Sub[];
    },
    noticeRecipients: async (propertyId) => {
      const { data, error } = await db.rpc('staff_push_notice_recipients_v1', { p_property_id: propertyId });
      if (error) { console.error('staff_push_notice_recipients_v1 failed:', error.code); return null; }
      return (data ?? []) as Sub[];
    },
    roleRecipients: async (propertyId, roles, toUser, skipUser) => {
      const { data, error } = await db.rpc('staff_push_role_recipients_v1', { p_property_id: propertyId, p_roles: roles, p_to_user: toUser, p_skip_user: skipUser });
      if (error) { console.error('staff_push_role_recipients_v1 failed:', error.code); return null; }
      return (data ?? []) as Sub[];
    },
    alertsLive: () => alertsLive(db),
    lowNames: async (propertyId) => {
      // the app's own rule: active, not optional, at or under its level (PostgREST cannot compare two columns, so the last step is here)
      const { data, error } = await db.from('inventory_items').select('name,qty_on_hand,reorder_below').eq('property_id', propertyId).eq('is_active', true).eq('is_optional', false)
        .not('reorder_below', 'is', null).order('name');
      if (error) { console.error('inventory_items read failed:', error.code); return null; }
      return ((data ?? []) as Array<{ name: string; qty_on_hand: number; reorder_below: number }>).filter((i) => Number(i.qty_on_hand) <= Number(i.reorder_below)).map((i) => i.name);
    },
    claim: async (key) => {
      const { data, error } = await db.rpc('staff_push_claim_v1', { p_key: key });
      if (error) { console.error('staff_push_claim_v1 failed:', error.code); return null; }
      return data === true;
    },
    stamp: async (ids, s) => {
      const { error } = await db.from('supply_reminders').update({ pushed_at: s.pushed_at, push_status: s.push_status }).in('id', ids);
      if (error) { console.error('supply_reminders stamp failed:', error.code); return false; }
      return true;
    },
    deleteSub: async (id) => { await db.from('staff_push_subscriptions').delete().eq('id', id); },
    touchSub: async (id) => { await db.from('staff_push_subscriptions').update({ last_ok_at: new Date(nowMs()).toISOString() }).eq('id', id); },
    push,
    log: (m) => console.warn(m),
  };
}
