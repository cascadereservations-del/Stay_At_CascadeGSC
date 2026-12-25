// staff_alerts_20270207: is the 5-minute "Do now" job (staff-alerts) running? The older senders ask this before a push the job has taken over, or one that now
// only shows in the app. No answer, an older database or a stopped job = false, so every older push goes out as before: that is the way back.
export async function alertsLive(db: { rpc: (fn: string) => PromiseLike<{ data: unknown; error: { code?: string } | null }> }): Promise<boolean> {
  try {
    const { data, error } = await db.rpc('staff_alerts_live_v1');
    return !error && data === true;
  } catch { return false; }
}
