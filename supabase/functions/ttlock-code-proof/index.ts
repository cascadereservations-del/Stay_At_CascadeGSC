// ttlock-code-proof: ONE-TIME test of one gateway-added code (see proof.ts). Never unlocks. Delete after the test.
import 'jsr:@supabase/functions-js/edge-runtime.d.ts';
import { handle } from './proof.ts';
Deno.serve((req: Request) => handle(req, (k) => Deno.env.get(k), (i, init) => fetch(i, init), () => Date.now()));
