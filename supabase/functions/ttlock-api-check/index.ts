// ttlock-api-check: ONE-TIME read-only TTLock sign-in test (see check.ts). Never unlocks. Delete after the test.
import 'jsr:@supabase/functions-js/edge-runtime.d.ts';
import { handle } from './check.ts';
Deno.serve((req: Request) => handle(req, (k) => Deno.env.get(k), (i, init) => fetch(i, init), () => Date.now()));
