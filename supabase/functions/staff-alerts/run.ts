// staff-alerts (staff_alerts_20270207): the 5-minute job behind "Do now". The database decides everything (staff_alerts_tick_v1: what is open, who is told, the
// words) and claims a buzz before it hands it over; this file only delivers and reports back how many phones each push reached.
//   1. tick -> pushes, Telegram lines, the 8 AM line
//   2. each push to its phones; one retry for a transient answer; a 404 or 410 deletes that phone
//   3. report -> who to tell next because nobody was reached (once: a second round is not reported again, Telegram has it by then)
//   4. Telegram, with sound, to the owner's chat (the Finance chat). The team chat has the cleaners in it, so it gets nothing new.
import type { PushResult } from '../_shared/C_webpush.ts';

export type Sub = { id: string; endpoint: string; p256dh: string; auth: string };
export type Msg = { title: string; body: string; url: string; tag: string };
export type Push = Msg & { to: string; user_id?: string; ids?: string[]; urgent: boolean; ttl: number };
export type Tick = { ok: boolean; open?: number; cleared_tasks?: number; pushes?: Push[]; telegram?: { id: string; text: string }[]; morning?: Push | null };
export type Report = { ok: boolean; pushes?: Push[]; telegram?: { id: string; text: string }[] };
export type Deps = {
  tick: () => Promise<Tick | null>; // null = the call failed
  report: (r: { to: string; ids: string[]; sent: number }[]) => Promise<Report | null>;
  recipients: (to: string, userId: string | null) => Promise<Sub[] | null>;
  push: ((s: Sub, m: Msg, o: { urgent: boolean; ttl: number }) => Promise<PushResult>) | null; // null = the VAPID secrets are not set
  deleteSub: (id: string) => Promise<void>;
  telegram: (text: string) => Promise<boolean>;
  log: (m: string) => void;
};
export type Outcome = { ok: boolean; open: number; cleared: number; pushes: number; sent: number; unreached: number; telegram: number; morning: number; error?: string };

export async function runAlerts(d: Deps): Promise<Outcome> {
  const out: Outcome = { ok: true, open: 0, cleared: 0, pushes: 0, sent: 0, unreached: 0, telegram: 0, morning: 0 };
  const t = await d.tick();
  if (!t?.ok) return { ...out, ok: false, error: 'tick_failed' };
  out.open = t.open ?? 0; out.cleared = t.cleared_tasks ?? 0;

  const deliver = async (p: Push): Promise<number> => {
    const subs = d.push ? await d.recipients(p.to, p.user_id ?? null) : [];
    if (subs === null) d.log(`staff alerts: phones for ${p.to} could not be read`);
    const one = async (s: Sub): Promise<number> => {
      try {
        const m = { title: p.title, body: p.body, url: p.url, tag: p.tag }, o = { urgent: p.urgent, ttl: p.ttl };
        let r = await d.push!(s, m, o);
        if (!r.ok && r.transient) r = await d.push!(s, m, o);
        if (r.gone) await d.deleteSub(s.id);
        return r.ok ? 1 : 0;
      } catch (e) { d.log(`staff alerts: a send threw (${String((e as Error)?.message ?? e).slice(0, 80)})`); return 0; }
    };
    return (await Promise.all((subs ?? []).map(one))).reduce((a, b) => a + b, 0); // side by side: a phone that hangs must not hold the others up
  };
  const send = async (list: Push[]) => {
    const res: { to: string; ids: string[]; sent: number }[] = [];
    for (const p of list) {
      const sent = await deliver(p);
      out.pushes++; out.sent += sent; if (!sent) out.unreached++;
      res.push({ to: p.to, ids: p.ids ?? [], sent });
    }
    return res;
  };

  const lines = [...(t.telegram ?? [])];
  const res = await send(t.pushes ?? []);
  if (res.some((r) => r.sent === 0)) {
    const r = await d.report(res);
    if (!r?.ok) { out.ok = false; out.error = 'report_failed'; }
    else { await send(r.pushes ?? []); lines.push(...(r.telegram ?? [])); }
  }
  for (const l of lines) if (await d.telegram(l.text)) out.telegram++; else d.log('staff alerts: a Telegram line did not go'); // the phones were told: the job still counts as run, or the older senders would start again beside it
  if (t.morning) out.morning = await deliver(t.morning);
  return out;
}
