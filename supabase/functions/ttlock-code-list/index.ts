// ttlock-code-list: ONE-TIME read-only list of the passcodes on the door lock (see list.ts). Never unlocks, never changes a code. Delete after the run.
import 'jsr:@supabase/functions-js/edge-runtime.d.ts';
import { handle } from './list.ts';
Deno.serve((req: Request) => handle(req, (k) => Deno.env.get(k), (i, init) => fetch(i, init), () => Date.now()));
