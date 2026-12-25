#!/usr/bin/env bash
# dn-preflight.sh: read-only (GitHub REST through gh). RUN.md A.2 and B.1. Stops (exit 1) if any pinned PR head or base moved, a PR is not open, a
# pinned branch moved, any check run on a pinned head is not completed/success (or there are none), a PR is not mergeable, or the test-193 change of
# #177 is not byte for byte the one #170 carries (that is what lets #170 merge cleanly after #177 with no rebase). One line per check, no secrets.
#   bash scripts/release/door-code-notices/dn-preflight.sh                              (GitHub only; A.2)
#   DN_STATE=state-before.txt bash scripts/release/door-code-notices/dn-preflight.sh    (B.1: also the switches line of dn-state.sql's output)
set -uo pipefail
STAY=repos/cascadereservations-del/Stay_At_CascadeGSC
STAFF=repos/cascadereservations-del/Cascade-Staff
# repo  pr  head (full)                                base ref                     base sha (full)
PINS=(
  "$STAY 170 f9ae9f251a1dd0c836ea3b9e985088d43925e879 main cbbd6b06c4f451b400a45b0e0da47656fbaf33f9"
  "$STAY 171 a94b5670a0d24652e17825e89207a1e6ada335f9 codex/cascade-waves-0-1-sol d5a1de72b2a7a33269e8e0eb1b83ec06e2fd317a"
  "$STAFF 79 6763276f75a9c469a9f3b9cb66399747e0565644 main 9fac41a0637017ac17ea6219cc4373c08411134a"
)
bad=0
say() { if [[ "$1" == ok ]]; then echo "ok      $2"; else echo "NOT OK  $2"; bad=1; fi; }
for p in "${PINS[@]}"; do
  read -r repo pr head bref bsha <<<"$p"
  name="${repo##*/} #$pr"
  got="$(gh api "$repo/pulls/$pr" --jq '[.state, .head.sha, .base.ref, .base.sha, (.mergeable|tostring)] | join(" ")' 2>/dev/null)" || { say no "$name: the PR could not be read"; continue; }
  read -r state gh_head gh_bref gh_bsha gh_merge <<<"$got"
  [[ "$state" == open ]] && say ok "$name open" || say no "$name is $state (expected open)"
  [[ "$gh_head" == "$head" ]] && say ok "$name head $head" || say no "$name head moved: $gh_head (pinned $head)"
  [[ "$gh_bref" == "$bref" ]] && say ok "$name base $bref" || say no "$name base is $gh_bref (pinned $bref)"
  live_base="$(gh api "$repo/branches/$bref" --jq .commit.sha 2>/dev/null)"
  [[ "$live_base" == "$bsha" ]] && say ok "$name base $bref at $bsha" || say no "$name base $bref moved: ${live_base:-unreadable} (pinned $bsha)"
  runs="$(gh api "$repo/commits/$head/check-runs?per_page=100" --jq '.check_runs[] | "\(.name)|\(.status)|\(.conclusion)"' 2>/dev/null)"
  n="$(grep -c . <<<"$runs")"; notok="$(grep -v '|completed|success$' <<<"$runs" | grep -c . )"
  if [[ -n "$runs" && "$n" -gt 0 && "$notok" -eq 0 ]]; then say ok "$name checks: $n of $n completed success"
  else say no "$name checks: $notok of $n not completed success ($(grep -v '|completed|success$' <<<"$runs" | tr '\n' ' '))"; fi
  [[ "$gh_merge" == true ]] && say ok "$name mergeable" || say no "$name mergeable is ${gh_merge:-unknown} (GitHub may still be computing it: run again in a minute)"
  behind="$(gh api "$repo/compare/$bsha...$head" --jq .behind_by 2>/dev/null)"
  [[ "$behind" == 0 ]] && say ok "$name holds everything live in $bref (behind 0)" || say no "$name is behind $bref by ${behind:-?}"
done
# the test-193 clock fix is on main (from #174), the same blob #170 carries: main's CI stays green after 2 PM Manila without #177
tmain="$(gh api "$STAY/contents/supabase/tests/database/door_codes.sql?ref=main" --jq .sha 2>/dev/null)"
t170="$(gh api "$STAY/contents/supabase/tests/database/door_codes.sql?ref=f9ae9f251a1dd0c836ea3b9e985088d43925e879" --jq .sha 2>/dev/null)"
[[ "$tmain" == 21f3c2505cedd1e1f0d97f59a7b1bf7f8c4cc85e && "$t170" == "$tmain" ]] \
  && say ok "main carries the test-193 clock fix (same blob as #170): #177 is not needed" \
  || say no "door_codes.sql test file: main ${tmain:-?}, #170 ${t170:-?} (expected both 21f3c250...)"
# the switches, from the state file (dn-state.sql output) when one is given
if [[ -n "${DN_STATE:-}" ]]; then
  if [[ -f "$DN_STATE" ]] && grep -qx 'S setting present {"enabled": true, "lock_writes": false, "auto_send_direct": false}' "$DN_STATE"; then
    say ok "switches: lock_writes false, auto_send_direct false ($DN_STATE)"
  else say no "switches: $DN_STATE does not read exactly 'S setting present {\"enabled\": true, \"lock_writes\": false, \"auto_send_direct\": false}'"; fi
else
  echo "skip    switches: no DN_STATE given (A.6 reads them; B.1 runs this with DN_STATE=<a fresh dn-state.sql output>)"
fi
[[ $bad -eq 0 ]] && echo "PREFLIGHT OK" || { echo "PREFLIGHT STOP: nothing was changed"; exit 1; }
