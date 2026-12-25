# guest-words-dec25: the guest message words and Cassy's "door code" go live (Stay PR 179). Functions only.

Two parts. **PART A** changes nothing live: run it any time before the owner's go-live yes. **PART B** is the live part: start it only after the owner's own
go-live yes for this release, typed in this task's own conversation and naming PR 179 (lesson 11). A yes for another release does not count.

```
powershell -NoProfile -ExecutionPolicy Bypass -File "<release worktree>\scripts\release\guest-words-dec25\release.ps1" -Part A
powershell -NoProfile -ExecutionPolicy Bypass -File "<release worktree>\scripts\release\guest-words-dec25\release.ps1" -Part B -OwnerYes "<his words, exactly>"
powershell -NoProfile -ExecutionPolicy Bypass -File "<release worktree>\scripts\release\guest-words-dec25\undo.ps1"
```

The release worktree is this branch (`release/guest-words-dec25`) checked out beside the Stay repository's other worktrees. The script makes `wt-gw-base`
(the base) and `wt-gw-fn` (PR 179 head) beside it, and writes its log to `rb-logs\guest-words-dec25` beside it. The repositories are public: keep the logs
on the laptop.

## What goes live

| What | Where | Commit |
|---|---|---|
| 11 edge functions | Stay PR 179, `claude/door-code-wording` into `codex/cascade-waves-0-1-sol` | `2888083ad2e145915851c0855191e2b3888bc658` |

Base (live now): `codex/cascade-waves-0-1-sol` at `d5a1de72b2a7a33269e8e0eb1b83ec06e2fd317a`. PR 179 is that plus 4 commits, 5 files:
`_shared/cascade-core/facts.ts` (Cassy's facts: "door code" in place of "door PIN"), `guest-messages/index.ts`, `stay.ts`, `templates.ts` (messages 1 and 2
ask only for what is still missing, message 2 becomes one warm note with the private link, "Door code" in message 3) and `templates.test.ts`.

No SQL, no database change, no setting changed. The new guest-messages code reads the existing `intake_guest_context_v1(text)` (service role only; the
token hash, never the token). Message 2 now also makes the guest's private link, as message 1 already does.

**Functions** (every one that imports a changed file, directly or not; worked out from the import graph and checked again by `gw-check.mjs rehearse`):
messenger-concierge-canary, airbnb-email-sync, release-expired-holds, submit-booking, telegram-expense, upload-booking-receipt, guest-reply-draft,
staff-reply-context, telegram-cassy, messenger-concierge, guest-messages (deploy order). Nine deploy with `--no-verify-jwt`; guest-reply-draft and
staff-reply-context keep sign-in required (config.toml). The checker stops on any other setting.
Why all eleven: facts.ts is bundled into each. Deploying only the two that change behaviour would leave nine live functions behind the functions branch,
and the next release's drift check would stop on them (lesson 9).

## PART A (nothing live changes)

1. GitHub: the run takes the `cascadereservations-del` sign-in for itself (`gh auth token --user`), checks `gh api user` answers as that account and that it
   can merge in Stay_At_CascadeGSC.
2. Fresh worktrees at the base and at PR 179 head (an old worktree keeps old line endings).
3. Practice run, offline (`gw-check.mjs rehearse`): PR 179 changes exactly the 5 files; the 11 functions are exactly the ones that import a changed file
   (of 61); for each, the release (head) and the undo (base) send the same file list and differ only in the changed files; the checker, given base text
   with Windows line endings, says ok against the base and names only the changed files against the head; it catches a wrong sign-in setting and a
   one-character difference. Needed: `REHEARSAL OK`.
4. `scripts/release/early-checks.sh plan.json` with `SOL_DIR=wt-gw-base`: PR 179 open, head pinned, merges cleanly, the functions branch not moved, behind 0,
   every check green; the cron secret name Set; the live state lines (`gw-state.sql`, read only): `intake_guest_context_v1(text)` present and runnable by
   the service role, `guest_message_log` present, `guest-messages-hourly` active at `5 * * * *`, the Vault secret Set; the 11 live functions are the base
   code (check-deploy-drift.mjs, and every function's sign-in setting). Needed: `EARLY CHECKS OK`.
5. `gw-check.mjs live --ref <base> --jwt --coverage`: each function's live source, downloaded one slug at a time, equals the base with every carriage return
   removed; its sign-in setting is the one in gw-functions.json; the changed files it imports were among the files compared. Needed: `GW CHECK OK`.
   Versions written down (`versions-A.txt`), for the record only: code decides, not numbers (lesson 3).
6. `guest-messages` without the cron secret answers 401 (project reachable, function guarded, nothing runs).
7. If deno is on the laptop: the guest-messages tests at the head. Otherwise skipped (the online checks ran them on the head).
8. Golden table before (needs deno and `CASCADE_PROBE_SECRET` set in that window; else skipped): golden-run.ts focus x1 against
   messenger-concierge-canary, which is the base code now. Sends nothing to anyone (the probe stubs every outward effect and deletes its own probe thread);
   spends about USD 0.10 to 0.60 on the golden-run key.

Ends with `PART A done`. Good until a pinned commit, the functions branch or a live function changes, 24 hours at most.

## PART B (live, only after the owner's yes)

1. Worktrees still at the pins and clean; early checks again (`EARLY CHECKS OK`).
2. alfred answers within 1 minute (the dry-run read goes through it).
3. Versions read fresh; a moved number is a note. The code compare runs again: live must still be the base (`GW CHECK OK`), else stop.
4. Deploy in order, each from `wt-gw-fn` with `supabase functions deploy <slug> --project-ref qkgfhsdppslwunarczeq --use-api --yes` (plus
   `--no-verify-jwt` where gw-functions.json says so), each followed by the code compare against the head:
   1. messenger-concierge-canary (not wired to Facebook). Then the golden table after, compared with the one before. **A note, not a stop**: golden runs
      differ run to run (in the 30 Sep before and after tables in the repository, 5 cases failed only in the after table); the facts change is covered by the
      460 messenger-concierge tests.
   2. airbnb-email-sync, release-expired-holds, submit-booking, telegram-expense, upload-booking-receipt, guest-reply-draft, staff-reply-context, telegram-cassy.
   3. messenger-concierge.
   4. guest-messages, outside minutes 2 to 9 of the hour (the hourly job runs at minute 5). Then: without the cron secret it answers 401.
5. **Dry run** (`gw-dry.sql`, then `gw-dry-read.sql`): the database asks the live guest-messages for `?dry=1` with the hourly job's own header (the secret is
   read from Vault inside the database and never printed). Needed: `D http 200 timed_out false error - ok true dry true rpc ...` and
   `D rows with an error 0`. What it proves: the new code is the one serving, it boots with all its modules (templates.ts, stay.ts, facts.ts), the secret
   check works, it reads the due list and plans each row (channel, hold). What it does not prove: the rendered words and the missing-details read; a dry
   run stops before both (index.ts). Those are proved by the tests and, live, by step 8. Its only write is the job's own heartbeat, as every hourly run.
6. All 11 compared once more against the head, and the repository's drift check from the head (`in sync`, no sign-in surprise for any function). Versions
   after: each up by one (a retried deploy raises it twice; a note).
7. Merge PR 179 (`gh pr ready 179`, `gh pr merge 179 --merge --match-head-commit 2888083a...`). A refused merge is a stop **without undo**: the live code is
   right, the branch must catch up the same day (lesson 9).
8. Wait for the first hourly run after the deploy (read at minute 7): `gw-after.sql` reads the job's heartbeat (ran since the deploy, succeeded, failures 0)
   and the message log rows since the deploy by message, channel and status (counts only). Heartbeat not clean: undo. A failed message row: stop for the
   coordinator (the messages already went; it may be the channel), undo ready. `-NoWaitHourly` skips this wait; then read it by hand later.

Any other failure after the first deploy runs `undo.ps1 -Only <the deployed ones, last first>` by itself, then stops.

## Undo

`undo.ps1`: deploys the named functions (default all 11, guest-messages first, the canary last) from `wt-gw-base` at the base with the same sign-in flags,
retries a failed deploy once, proves with `gw-check.mjs live --ref <base>` that live is the base again, and if PR 179 was merged into the functions branch,
reverts that merge (`git revert -m 1`) and pushes, so the branch matches live. About 5 minutes. No database part. Rehearsed offline in PART A step 3 (the undo
sends exactly the base's files, which differ from the release only in the changed files).

## Finish with a short summary

Live or stopped (step, what changed, what did not); times; PART A results (REHEARSAL OK, EARLY CHECKS OK, GW CHECK OK); versions before and after; the dry-run
D lines; the golden note (new failing cases, if any); the merge commit; the A lines of the first hourly run; what was not checked. No names, no booking ids,
no links, no secrets.
