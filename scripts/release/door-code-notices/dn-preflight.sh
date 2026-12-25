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
  "$STAY 177 2684b7e88baecc00d181e503d04991ed899b7c94 main 69e813c72234efc386dea5a567e3bbbfbb294773"
  "$STAY 170 c9fa84f222b8197bd0d5876b4d1c542df0548dbd main 69e813c72234efc386dea5a567e3bbbfbb294773"
  "$STAY 171 c3222bade3b8fd0d566f398320bed4571f45b6f2 codex/cascade-waves-0-1-sol 06ad1dccd825d8ef8912ff3a13f1c10104136826"
  "$STAFF 79 63a9befef6bac85a4e1916d760af5888b2cfc7b4 main c6dcbe041821c60b933766bf9590f7f6f55a1b96"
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
done
# #177 merges first; #170 carries the very same test-193 change, so its merge after #177 is clean with no rebase and main's tree after both is #170's own
t177="$(gh api "$STAY/contents/supabase/tests/database/door_codes.sql?ref=2684b7e88baecc00d181e503d04991ed899b7c94" --jq .sha 2>/dev/null)"
t170="$(gh api "$STAY/contents/supabase/tests/database/door_codes.sql?ref=c9fa84f222b8197bd0d5876b4d1c542df0548dbd" --jq .sha 2>/dev/null)"
f177="$(gh api "$STAY/compare/69e813c72234efc386dea5a567e3bbbfbb294773...2684b7e88baecc00d181e503d04991ed899b7c94" --jq '[.files[].filename] | join(",")' 2>/dev/null)"
[[ -n "$t177" && "$t177" == "$t170" && "$f177" == "supabase/tests/database/door_codes.sql" ]] \
  && say ok "#177 changes only door_codes.sql, and that file is the same blob at #170's head (no conflict when #170 merges after #177)" \
  || say no "#177 vs #170: test file blobs ${t177:-?} / ${t170:-?}, #177 files: ${f177:-?} (expected the one test file, same blob)"
# the switches, from the state file (dn-state.sql output) when one is given
if [[ -n "${DN_STATE:-}" ]]; then
  if [[ -f "$DN_STATE" ]] && grep -qx 'S setting present {"enabled": true, "lock_writes": false, "auto_send_direct": false}' "$DN_STATE"; then
    say ok "switches: lock_writes false, auto_send_direct false ($DN_STATE)"
  else say no "switches: $DN_STATE does not read exactly 'S setting present {\"enabled\": true, \"lock_writes\": false, \"auto_send_direct\": false}'"; fi
else
  echo "skip    switches: no DN_STATE given (A.6 reads them; B.1 runs this with DN_STATE=<a fresh dn-state.sql output>)"
fi
[[ $bad -eq 0 ]] && echo "PREFLIGHT OK" || { echo "PREFLIGHT STOP: nothing was changed"; exit 1; }
