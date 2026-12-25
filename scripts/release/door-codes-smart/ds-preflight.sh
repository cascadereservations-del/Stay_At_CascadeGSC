#!/usr/bin/env bash
# ds-preflight.sh: read-only (GitHub REST through gh). Steps 1.2 and 3.1 of RUN.md. Stops (exit 1) if any pinned PR head or base moved, a PR is not
# open, a pinned branch moved, or any check run on a pinned head is not completed/success (or there are none). Prints one line per check, no secrets.
#   bash scripts/release/door-codes-smart/ds-preflight.sh                       (GitHub only; step 1.2)
#   DS_STATE=state-before.txt bash scripts/release/door-codes-smart/ds-preflight.sh   (step 3.1: also the switches line of ds-state.sql's output)
set -uo pipefail
STAY=repos/cascadereservations-del/Stay_At_CascadeGSC
STAFF=repos/cascadereservations-del/Cascade-Staff
# repo  pr  head (full)                                base ref                     base sha (full)
PINS=(
  "$STAY 167 7918cdff32e4dda90f0e7d67c3cf1c27e6967d30 codex/cascade-waves-0-1-sol 62a2e910f6fa0b989ab737bbd3a31e98e000b3cb"
  "$STAY 169 3d23aa2847962a3429d6a13c375e1b942adbb0d7 codex/cascade-waves-0-1-sol 62a2e910f6fa0b989ab737bbd3a31e98e000b3cb"
  "$STAY 168 3d1dbcd422645fca64bbc32511aa922d9499d2e2 main 676c0417f9b934aab8297ee41aa90ad83dc76eb1"
  "$STAFF 76 624208a58399f471ef7cb64c5a1ca5e959de0857 main 3f64d372c3175cd01261c419f08e5c546300342d"
  "$STAFF 77 892d9d86c7d14b2b2adf1d7e9b8ac9f387123b4e claude/pay-words 624208a58399f471ef7cb64c5a1ca5e959de0857"
)
bad=0
say() { if [[ "$1" == ok ]]; then echo "ok      $2"; else echo "NOT OK  $2"; bad=1; fi; }
for p in "${PINS[@]}"; do
  read -r repo pr head bref bsha <<<"$p"
  name="${repo##*/} #$pr"
  got="$(gh api "$repo/pulls/$pr" --jq '[.state, .head.sha, .base.ref, .base.sha] | join(" ")' 2>/dev/null)" || { say no "$name: the PR could not be read"; continue; }
  read -r state gh_head gh_bref gh_bsha <<<"$got"
  [[ "$state" == open ]] && say ok "$name open" || say no "$name is $state (expected open)"
  [[ "$gh_head" == "$head" ]] && say ok "$name head $head" || say no "$name head moved: $gh_head (pinned $head)"
  [[ "$gh_bref" == "$bref" ]] && say ok "$name base $bref" || say no "$name base is $gh_bref (pinned $bref)"
  live_base="$(gh api "$repo/branches/$bref" --jq .commit.sha 2>/dev/null)"
  [[ "$live_base" == "$bsha" ]] && say ok "$name base $bref at $bsha" || say no "$name base $bref moved: ${live_base:-unreadable} (pinned $bsha)"
  runs="$(gh api "$repo/commits/$head/check-runs?per_page=100" --jq '.check_runs[] | "\(.name)|\(.status)|\(.conclusion)"' 2>/dev/null)"
  n="$(grep -c . <<<"$runs")"; notok="$(grep -v '|completed|success$' <<<"$runs" | grep -c . )"
  if [[ -n "$runs" && "$n" -gt 0 && "$notok" -eq 0 ]]; then say ok "$name checks: $n of $n completed success"
  else say no "$name checks: $notok of $n not completed success ($(grep -v '|completed|success$' <<<"$runs" | tr '\n' ' '))"; fi
done
# #167 and #169 both go into sol: they must merge into one tree without a conflict (GitHub's own test merge of each against sol)
for pr in 167 169; do
  m="$(gh api "$STAY/pulls/$pr" --jq '.mergeable' 2>/dev/null)"
  [[ "$m" == true ]] && say ok "Stay_At_CascadeGSC #$pr mergeable" || say no "Stay_At_CascadeGSC #$pr mergeable is ${m:-unknown} (GitHub may still be computing it: run again in a minute)"
done
# the switches, from the state file (ds-state.sql output) when one is given
if [[ -n "${DS_STATE:-}" ]]; then
  if [[ -f "$DS_STATE" ]] && grep -qx 'S setting present {"enabled": true, "lock_writes": false, "auto_send_direct": false}' "$DS_STATE"; then
    say ok "switches: lock_writes false, auto_send_direct false ($DS_STATE)"
  else say no "switches: $DS_STATE does not read exactly 'S setting present {\"enabled\": true, \"lock_writes\": false, \"auto_send_direct\": false}'"; fi
else
  echo "skip    switches: no DS_STATE given (step 2.1 reads them; step 3.1 runs this with DS_STATE=state-before.txt)"
fi
[[ $bad -eq 0 ]] && echo "PREFLIGHT OK" || { echo "PREFLIGHT STOP: nothing was changed"; exit 1; }
