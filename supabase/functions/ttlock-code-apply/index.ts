// ttlock-code-apply: ONE-TIME named passcode changes on one door lock (see apply.ts). Never unlocks or locks. Delete after the run.
import 'jsr:@supabase/functions-js/edge-runtime.d.ts';
import { handle } from './apply.ts';
Deno.serve((req: Request) => handle(req, (k) => Deno.env.get(k), (i, init) => fetch(i, init), () => Date.now()));
