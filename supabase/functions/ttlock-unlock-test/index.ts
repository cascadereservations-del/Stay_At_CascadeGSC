// ttlock-unlock-test: ONE-TIME unlock and lock connection test (see run.ts). Delete after the test.
import 'jsr:@supabase/functions-js/edge-runtime.d.ts';
import { handle } from './run.ts';
Deno.serve((req: Request) => handle(req, (k) => Deno.env.get(k), (i, init) => fetch(i, init), () => Date.now(), (ms) => new Promise((r) => setTimeout(r, ms))));
