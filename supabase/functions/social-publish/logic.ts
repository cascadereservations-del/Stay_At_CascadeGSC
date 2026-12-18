// social-publish / logic.ts (s137, social posts Phase A): the pure state machine. No network, no Supabase import: the database and the Graph API come in
// through PublishDeps, so a test drives it with a fake Graph.
// Every 15 minutes (pg_cron social-publish-15m -> social_cron_v1 -> net.http_post with the vault cron secret):
//   1. app_settings.social.on false: nothing. Due rows by social_due_v1 (approved, publish_at <= now, attempts < 3, oldest first, at most 3).
//   2. publish_live false or no META_SOCIAL_TOKEN: each due row gets error 'waiting_for_meta' (status stays approved, attempts unchanged). Nothing is sent.
//   3. Otherwise, per row: claim it (approved -> publishing, only if still approved), then
//      Instagram (skipped once ig_media_id is set, so it is never published twice): the IG user id from GET /{PAGE_ID}?fields=instagram_business_account
//        (cached in app_settings.social.ig_user_id); reuse ig_container_id or POST /{ig}/media {image_url, caption}; poll GET /{container}?fields=status_code
//        every 5 s up to 40 s; FINISHED -> POST /{ig}/media_publish {creation_id}, store ig_media_id at once, then the permalink.
//        Not finished yet: keep the container id, back to approved, the next run tries again (no attempt counted).
//      Facebook (skipped once fb_post_id is set): POST /{PAGE_ID}/photos {url, message}.
//      Both done: published. An error: attempts + 1, failed at 3 else approved, error = a short Meta code and message (never the token).
// The token travels only in the Authorization header (deps.ts); nothing here sees or logs it. One log line per row: id, step, ok.

export const GRAPH = 'https://graph.facebook.com/v21.0';
export const DEFAULT_PAGE_ID = '699640026568720'; // the Cascade Facebook Page, as messenger-concierge has it
export const HOUSE_PROPERTY_ID = '6ae230f4-c189-4547-84b1-cb6e0b2cc9bd';
export const MAX_ATTEMPTS = 3;
export const POLL_EVERY_MS = 5_000;
export const POLL_FOR_MS = 40_000;
/** The whole run stops claiming new rows after this long (the database's request gives up at 60 s). */
export const RUN_BUDGET_MS = 50_000;

export type Status = 'draft' | 'approved' | 'skipped' | 'publishing' | 'published' | 'failed';
export type PostRow = {
  id: string; status: Status; image_url: string; caption: string; hashtags: string[]; attempts: number;
  ig_container_id: string | null; ig_media_id: string | null; ig_permalink: string | null; fb_post_id: string | null;
};
export type Settings = { on: boolean; publish_live: boolean; ig_user_id: string | null };
export type Patch = Partial<Pick<PostRow, 'status' | 'attempts' | 'ig_container_id' | 'ig_media_id' | 'ig_permalink' | 'fb_post_id'>> & { error?: string | null };

/** One Graph answer: ok with its JSON, or the parts of a Graph error that are safe to keep. */
export type GraphResult = { ok: true; json: Record<string, unknown> } | { ok: false; status: number; code: string; message: string };
export type Graph = {
  get: (path: string, fields: string) => Promise<GraphResult>;
  post: (path: string, form: Record<string, string>) => Promise<GraphResult>;
};

export type PublishDeps = {
  nowMs: () => number;
  sleep: (ms: number) => Promise<void>;
  settings: () => Promise<Settings | null>;
  saveIgUserId: (id: string) => Promise<void>;
  due: () => Promise<PostRow[] | null>;
  /** approved -> publishing for this row only while it is still approved; false = someone else has it now. null = failed. */
  claim: (id: string) => Promise<boolean | null>;
  patch: (id: string, p: Patch) => Promise<boolean>;
  /** The rows still approved get the error only (status and attempts untouched). */
  markWaiting: (ids: string[]) => Promise<boolean>;
  /** null when META_SOCIAL_TOKEN is empty. */
  graph: Graph | null;
  pageId: string;
  log: (m: string) => void;
};

export const fullCaption = (r: Pick<PostRow, 'caption' | 'hashtags'>): string =>
  r.hashtags?.length ? `${r.caption}\n\n${r.hashtags.join(' ')}` : r.caption;

/** A short, token-free error text for the row: "meta_<code>: <message>", at most 300 characters. Long opaque runs (a token, a trace id) are cut out. */
export function errorText(code: string, message: string): string {
  const clean = String(message ?? '').replace(/[\u0000-\u001f\u007f]+/g, ' ').replace(/\b[A-Za-z0-9_-]{32,}\b/g, '[x]').replace(/\s+/g, ' ').trim().slice(0, 200);
  const c = String(code ?? '').replace(/[^A-Za-z0-9_]/g, '').slice(0, 40) || 'error';
  return (clean ? `${c}: ${clean}` : c).slice(0, 300);
}

class StepError extends Error {
  constructor(public step: string, public text: string) { super(text); }
}
const fail = (step: string, r: GraphResult & { ok: false }) => new StepError(step, errorText(r.code, r.message));
const idOf = (j: Record<string, unknown>, k = 'id'): string | null => (typeof j[k] === 'string' && j[k] ? String(j[k]) : typeof j[k] === 'number' ? String(j[k]) : null);

export type RowOutcome = { id: string; step: string; ok: boolean; status?: Status; error?: string };
export type PublishOutcome = { ok: boolean; reason?: string; skipped?: string; due: number; waiting_for_meta?: number; rows: RowOutcome[] };

/** The Instagram user id: the cached one, else the Page's instagram_business_account (then cached). */
async function igUser(d: PublishDeps, g: Graph, s: Settings): Promise<string> {
  if (s.ig_user_id) return s.ig_user_id;
  const r = await g.get(d.pageId, 'instagram_business_account');
  if (!r.ok) throw fail('ig_user', r);
  const acc = r.json.instagram_business_account as Record<string, unknown> | undefined;
  const id = acc && idOf(acc);
  if (!id) throw new StepError('ig_user', 'no_instagram_account: the Page has no linked Instagram business account');
  s.ig_user_id = id;
  await d.saveIgUserId(id);
  return id;
}

/** One row, already claimed (publishing). Returns where it ended. */
async function publishRow(row: PostRow, d: PublishDeps, g: Graph, s: Settings, deadlineMs: number): Promise<RowOutcome> {
  let step = 'instagram';
  try {
    if (!row.ig_media_id) {
      const ig = await igUser(d, g, s);
      let container = row.ig_container_id;
      if (!container) {
        step = 'ig_container';
        const r = await g.post(`${ig}/media`, { image_url: row.image_url, caption: fullCaption(row) });
        if (!r.ok) throw fail(step, r);
        container = idOf(r.json);
        if (!container) throw new StepError(step, 'no_id: Instagram gave no container id');
        await d.patch(row.id, { ig_container_id: container });
      }
      step = 'ig_status';
      let code = '';
      const until = Math.min(d.nowMs() + POLL_FOR_MS, deadlineMs);
      for (;;) {
        const r = await g.get(container, 'status_code');
        if (!r.ok) throw fail(step, r);
        code = String(r.json.status_code ?? '');
        if (code === 'FINISHED' || code === 'ERROR' || code === 'EXPIRED') break;
        if (d.nowMs() + POLL_EVERY_MS > until) break;
        await d.sleep(POLL_EVERY_MS);
      }
      if (code === 'ERROR' || code === 'EXPIRED') {
        await d.patch(row.id, { ig_container_id: null }); // a dead container: the next try makes a new one
        throw new StepError(step, `container_${code.toLowerCase()}: Instagram could not prepare the photo`);
      }
      if (code !== 'FINISHED') {
        await d.patch(row.id, { status: 'approved', ig_container_id: container, error: null }); // not ready: try again next run, no attempt counted
        return { id: row.id, step: 'ig_pending', ok: true, status: 'approved' };
      }
      step = 'ig_publish';
      const p = await g.post(`${ig}/media_publish`, { creation_id: container });
      if (!p.ok) throw fail(step, p);
      const media = idOf(p.json);
      if (!media) throw new StepError(step, 'no_id: Instagram gave no media id');
      row.ig_media_id = media;
      await d.patch(row.id, { ig_media_id: media }); // stored at once: Instagram is never published twice
      step = 'ig_permalink';
      const l = await g.get(media, 'permalink');
      const link = l.ok && typeof l.json.permalink === 'string' && l.json.permalink.startsWith('https://') ? l.json.permalink.slice(0, 500) : null;
      if (link) await d.patch(row.id, { ig_permalink: link });
      else d.log(`social-publish ${row.id} ig_permalink fail`);
    }
    if (!row.fb_post_id) {
      step = 'facebook';
      const r = await g.post(`${d.pageId}/photos`, { url: row.image_url, message: fullCaption(row) });
      if (!r.ok) throw fail(step, r);
      const fb = idOf(r.json, 'post_id') ?? idOf(r.json);
      if (!fb) throw new StepError(step, 'no_id: Facebook gave no post id');
      row.fb_post_id = fb;
      await d.patch(row.id, { fb_post_id: fb });
    }
    await d.patch(row.id, { status: 'published', error: null });
    return { id: row.id, step: 'published', ok: true, status: 'published' };
  } catch (e) {
    const text = e instanceof StepError ? e.text : errorText('error', 'unexpected');
    const failedStep = e instanceof StepError ? e.step : step;
    const attempts = (row.attempts ?? 0) + 1;
    const status: Status = attempts >= MAX_ATTEMPTS ? 'failed' : 'approved';
    await d.patch(row.id, { status, attempts, error: text });
    return { id: row.id, step: failedStep, ok: false, status, error: text };
  }
}

export async function runPublish(d: PublishDeps): Promise<PublishOutcome> {
  const start = d.nowMs();
  const out: PublishOutcome = { ok: true, due: 0, rows: [] };
  const s = await d.settings();
  if (s === null) return { ...out, ok: false, reason: 'settings_failed' };
  if (!s.on) return { ...out, skipped: 'off' };
  const due = await d.due();
  if (due === null) return { ...out, ok: false, reason: 'rpc_failed' };
  out.due = due.length;
  if (!due.length) return { ...out, skipped: 'none_due' };
  if (!s.publish_live || !d.graph) {
    const ok = await d.markWaiting(due.map((r) => r.id));
    for (const r of due) d.log(`social-publish ${r.id} waiting_for_meta ${ok}`);
    return { ...out, ok, waiting_for_meta: due.length, ...(ok ? {} : { reason: 'rpc_failed' }) };
  }
  for (const row of due) {
    if (d.nowMs() - start > RUN_BUDGET_MS) { d.log(`social-publish ${row.id} budget false`); out.rows.push({ id: row.id, step: 'budget', ok: false }); continue; }
    const c = await d.claim(row.id);
    if (c === null) { out.ok = false; out.reason = 'rpc_failed'; out.rows.push({ id: row.id, step: 'claim', ok: false }); d.log(`social-publish ${row.id} claim false`); continue; }
    if (!c) { out.rows.push({ id: row.id, step: 'taken', ok: true }); d.log(`social-publish ${row.id} taken true`); continue; }
    const res = await publishRow({ ...row, hashtags: row.hashtags ?? [] }, d, d.graph, s, start + RUN_BUDGET_MS);
    out.rows.push(res);
    d.log(`social-publish ${row.id} ${res.step} ${res.ok}`);
  }
  return out;
}

// ---- the request ------------------------------------------------------------------------------------------------------------------------------------------------------
export const CORS_H = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, apikey, x-client-info, content-type, x-cascade-cron-secret',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
export const reply = (data: unknown, status = 200) => new Response(JSON.stringify(data), { status, headers: { ...CORS_H, 'Content-Type': 'application/json' } });

/** Preflight, method, caller (the cron secret or the service-role bearer, both constant-time), then runPublish. The body is not read. */
export async function handle(req: Request, o: { authorized: (req: Request) => boolean; deps: PublishDeps }): Promise<Response> {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: CORS_H });
  if (req.method !== 'POST') return reply({ ok: false, reason: 'method_not_allowed' }, 405);
  if (!o.authorized(req)) return reply({ ok: false, reason: 'unauthorized' }, 401);
  await req.body?.cancel().catch(() => {});
  const out = await runPublish(o.deps);
  return reply(out, out.ok ? 200 : 502);
}
