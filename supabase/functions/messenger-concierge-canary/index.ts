// Canary of messenger-concierge (D-476, 2026-12-16): the same code under another slug, never wired to Facebook.
// Golden runs probe it (CASCADE_PROBE_URL=.../functions/v1/messenger-concierge-canary) before live Cassy changes.
// Deploy with --no-verify-jwt, like messenger-concierge (the probe sends no JWT).
import '../messenger-concierge/index.ts';
