// social-publish / deps.ts (s137): the database side and the Graph API, behind PublishDeps so a test can assert the exact table, RPC and argument names.
// The service role reads app_settings key social, runs social_due_v1 and updates public.social_posts (select, update granted by the s137 migration).
// The Meta token (META_SOCIAL_TOKEN) goes only in the Authorization header of a Graph request: never in a URL, a log line, an error text or a row.
import { GRAPH, type Graph, type GraphResult, type Patch, type PostRow, type PublishDeps, type Settings } from './logic.ts';

// deno-lint-ignore no-explicit-any
export type DbLike = { rpc: (fn: string, args?: Record<string, unknown>) => PromiseLike<{ data: any; error: { code?: string } | null }>; from: (t: string) => any };

const GRAPH_TIMEOUT_MS = 15_000;
const PATH_RE = /^[0-9A-Za-z_]{1,64}(\/(media|media_publish|photos))?$/;
const FIELDS_RE = /^[a-z_,]{1,80}$/;

/** The Graph client on one token. Errors keep only Meta's code, subcode and message. */
/** The abort signal of a request that may take at most `ms` (a test passes one that never fires, so no timer outlives it). */
export type Timeout = (ms: number) => AbortSignal | undefined;

export function makeGraph(token: string, fetcher: typeof fetch = fetch, timeout: Timeout = (ms) => AbortSignal.timeout(ms)): Graph {
  const call = async (method: 'GET' | 'POST', path: string, fields: string | null, form: Record<string, string> | null): Promise<GraphResult> => {
    if (!PATH_RE.test(path) || (fields !== null && !FIELDS_RE.test(fields))) return { ok: false, status: 0, code: 'bad_path', message: '' };
    const url = `${GRAPH}/${path}${fields ? `?fields=${fields}` : ''}`;
    let r: Response;
    try {
      r = await fetcher(url, {
        method,
        headers: { Authorization: `Bearer ${token}`, ...(form ? { 'Content-Type': 'application/x-www-form-urlencoded' } : {}) },
        ...(form ? { body: new URLSearchParams(form).toString() } : {}),
        signal: timeout(GRAPH_TIMEOUT_MS),
      });
    } catch (e) {
      return { ok: false, status: 0, code: (e as Error)?.name === 'TimeoutError' ? 'timeout' : 'network', message: '' };
    }
    let j: Record<string, unknown> | null = null;
    try { j = await r.json(); } catch { j = null; }
    if (r.ok && j && !j.error) return { ok: true, json: j };
    const err = (j?.error ?? {}) as Record<string, unknown>;
    const code = typeof err.code === 'number' || typeof err.code === 'string'
      ? `meta_${err.code}${err.error_subcode != null ? `_${err.error_subcode}` : ''}` : `http_${r.status}`;
    return { ok: false, status: r.status, code, message: typeof err.message === 'string' ? err.message : '' };
  };
  return {
    get: (path, fields) => call('GET', path, fields, null),
    post: (path, form) => call('POST', path, null, form),
  };
}

const COLS = 'id,status,image_url,caption,hashtags,attempts,ig_container_id,ig_media_id,ig_permalink,fb_post_id';

export function makeDeps(o: { db: DbLike; graph: Graph | null; pageId: string; nowMs: () => number; sleep?: (ms: number) => Promise<void> }): PublishDeps {
  const { db } = o;
  const readSetting = async (): Promise<Record<string, unknown> | null> => {
    const { data, error } = await db.from('app_settings').select('value').eq('key', 'social').maybeSingle();
    if (error) { console.error('app_settings read failed:', error.code); return null; }
    const v = data?.value;
    return v && typeof v === 'object' && !Array.isArray(v) ? v as Record<string, unknown> : {};
  };
  return {
    nowMs: o.nowMs,
    sleep: o.sleep ?? ((ms) => new Promise((r) => setTimeout(r, ms))),
    settings: async (): Promise<Settings | null> => {
      const v = await readSetting();
      if (v === null) return null;
      return { on: v.on !== false, publish_live: v.publish_live === true, ig_user_id: typeof v.ig_user_id === 'string' && /^[0-9]{1,40}$/.test(v.ig_user_id) ? v.ig_user_id : null };
    },
    saveIgUserId: async (id) => {
      const v = await readSetting();
      if (v === null) return;
      const { error } = await db.from('app_settings').update({ value: { ...v, ig_user_id: id }, updated_at: new Date(o.nowMs()).toISOString() }).eq('key', 'social');
      if (error) console.error('app_settings ig_user_id save failed:', error.code);
    },
    due: async () => {
      const { data, error } = await db.rpc('social_due_v1');
      if (error) { console.error('social_due_v1 failed:', error.code); return null; }
      return ((data ?? []) as Array<Record<string, unknown>>).map((r) => Object.fromEntries(COLS.split(',').map((k) => [k, r[k] ?? null])) as unknown as PostRow);
    },
    claim: async (id) => {
      const { data, error } = await db.from('social_posts').update({ status: 'publishing' }).eq('id', id).eq('status', 'approved').select('id');
      if (error) { console.error('social_posts claim failed:', error.code); return null; }
      return (data ?? []).length === 1;
    },
    patch: async (id, p: Patch) => {
      const { error } = await db.from('social_posts').update(p).eq('id', id);
      if (error) { console.error('social_posts update failed:', error.code); return false; }
      return true;
    },
    markWaiting: async (ids) => {
      const { error } = await db.from('social_posts').update({ error: 'waiting_for_meta' }).in('id', ids).eq('status', 'approved');
      if (error) { console.error('social_posts waiting update failed:', error.code); return false; }
      return true;
    },
    graph: o.graph,
    pageId: o.pageId,
    log: (m) => console.warn(m),
  };
}
