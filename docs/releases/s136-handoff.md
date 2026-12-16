# s136 hand-off for the desktop chat: optional and critical stock, supply reminders

Approved by Lloyd 2026-12-16 ("Start items 1 and 2", then "Build it" for photo and last bought price).
Three draft PRs. Nothing is merged or deployed yet.

1. Stay_At_CascadeGSC #63 (base main): migration supabase/migrations/20270104000000_s136_stock_flags_supply_reminders.sql,
   test supabase/tests/database/s136_stock_flags_supply_reminders.sql, rollback supabase/rollbacks/20270104_s136_stock_flags_supply_reminders.sql.
2. Stay_At_CascadeGSC #64 (base codex/cascade-waves-0-1-sol): new edge function notify-staff-supply; daily-digest and telegram-expense skip optional items.
3. Cascade-Staff #21 (base main): Staff 3.4.90.

## Order (stop at the first failure)
1. Read the migration header. Apply it to the Cascade project. The guards raise 55000 and change nothing if a live body differs from what the migration expects. If that happens, stop and report the message.
2. Run the pgTAP test file against the project (or a branch). Expect 87 of 87.
3. On the #64 branch, run real `deno test` for notify-staff-supply, notify-staff-inbox, daily-digest and telegram-expense. These ran only under Bun so far.
4. Deploy notify-staff-supply (verify_jwt off, as in config.toml), then daily-digest and telegram-expense. Do NOT redeploy notify-staff-inbox, messenger-concierge, canary or telegram-cassy; the D-478 chat owns those.
5. Check: `select jobname, schedule from cron.job where jobname like 'supply-%'` shows the 07:00, 16:00 and Sunday 17:00 Manila jobs.
6. Live test: as owner, mark one test item Critical, set its count to 0, and check that one push arrives with the item name only. Then set it back.
7. Merge order once Lloyd says so: #63, then #64, then #21 (the app calls the new RPCs, so it goes live last).
8. Run the drift check after deploying.

## Rollback
supabase/rollbacks/20270104_s136_stock_flags_supply_reminders.sql restores every patched function body byte for byte, unschedules the jobs and drops the new objects. Revert #21 to put Staff 3.4.89 back.

## Known limits
- The first 07:00 run reports every item that is low that morning, since nothing is marked as already low yet.
- Changing the flags adds no row to the item change history.
- Telegram count cards still say "below reorder" for optional items.

## Added 2026-12-16: reply coach (Lloyd: "Build the reply coach")
- Stay_At_CascadeGSC #65 (base codex/cascade-waves-0-1-sol): new edge function reply-coach (verify_jwt on). Run real `deno test` and `deno check` on it, then deploy it. It needs no new secret: it uses the OpenRouter bot key already set. No database change.
- Cascade-Staff #22 (stacked on #21): Staff 3.4.91. Merge it after #21, and only after reply-coach is deployed.
- Live test: in the Inbox, open Check before you send on a test reply. Check that the Reply coach panel appears, that Use this fills the box without sending, and that the llm_usage table gets one row with no message text.
- It switches itself off on 2027-03-16 23:59 Manila. Remove it after that date.

## Receipt reading for Mark as Paid (PR #66, Stay_At_CascadeGSC, branch claude/staff-pay-read, base codex/cascade-waves-0-1-sol)
The app side is already live in Cascade-Staff (pay/C_admin.js, approved board 6 on 14 Dec). Only the server mode was missing.
1. On the branch: `deno test supabase/functions/staff-payment-proof/` and `deno check supabase/functions/staff-payment-proof/index.ts`. Cloud ran them with bun only (27 pass, 0 fail).
2. Deploy `staff-payment-proof` only. No new secret, no database change, verify_jwt stays true. Not a Cassy function.
3. Live test as owner: open a demo staff pay request, Mark as Paid, pick a payment screenshot. The amount and reference should fill as "From screenshot". Cancel; do not settle.
4. Merge #66 after the deploy, on Lloyd's word.
Rollback: redeploy staff-payment-proof from codex/cascade-waves-0-1-sol before #66. The app falls back to typing by hand.

## Combined order for one desktop chat (16 Dec, after the Cassy fix went live from 081a2d7f)
PRs #64, #65 and #66 all branch from 081a2d7f, the same code as the live Cassy deploy, so they carry the same shared files.
1. Run the steps above in order, merging each PR as its step goes live: #63, then #64 and Cascade-Staff #21, then #65 and Cascade-Staff #22, then #66.
2. WAITS ON LLOYD'S YES: redeploy the 9 drifting functions from the updated codex/cascade-waves-0-1-sol head (after #66 merges): airbnb-email-sync, guest-messages, guest-reply-draft, release-expired-holds, staff-guest-details, staff-inbox-recent, submit-booking, submit-cleaning, upload-booking-receipt.
   Do NOT redeploy telegram-expense from 081a2d7f: #64 already redeployed it with the optional-item change, and an older copy would undo it.
3. Drift check: every live function version matches the merged sol head.
