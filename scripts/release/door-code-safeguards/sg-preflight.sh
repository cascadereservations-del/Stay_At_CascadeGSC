#!/usr/bin/env bash
# sg-preflight.sh: read-only (GitHub REST through gh). Step 1.2 of RUN.md. Stops (exit 1) if any pinned PR head or base moved, a PR is not open, or any
# check run on a pinned head is not completed/success (or there are none). Prints one line per check, no secrets.
#   bash scripts/release/door-code-safeguards/sg-preflight.sh
set -uo pipefail
STAY=repos/cascadereservations-del/Stay_At_CascadeGSC
STAFF=repos/cascadereservations-del/Cascade-Staff
# repo  pr  head (full)                                base ref                     base sha (full)
PINS=(
  "$STAY 166 d56a2c0c04379150f4c242393384d08427558244 codex/cascade-waves-0-1-sol 52ff49bccf7c0745889c4528b4d13259e62aebdf"
  "$STAY 165 4c2366279cc6d03f933b8be9c482b643452d710d main 3e0526a596f8132d521033dd1e77d82c09d980b1"
  "$STAFF 75 dd5f1ad3e6555ec47dea0ce067eb18d359d3fc2d main 862dc75670c1eba3e602cccd4ac0878474f9695f"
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
[[ $bad -eq 0 ]] && echo "PREFLIGHT OK" || { echo "PREFLIGHT STOP: nothing was changed"; exit 1; }
