#!/usr/bin/env bash
# Waits until the Staff app that people open is the new version, by reading the live files themselves. Read-only.
# Why: on 24 and 25 Dec 2026 the app was live in under a minute, but the laptop waited about 7 and 8 minutes more on the wrong page or a cut-off loop.
#   bash scripts/release/wait-for-app.sh <version, such as 3.11.16> <shell, such as cs-shell-v162> [seconds to wait, default 300]
set -uo pipefail
VERSION="${1:?version}"; SHELL_NAME="${2:?shell name}"; LIMIT="${3:-300}"
URL="${CASCADE_STAFF_URL:-https://cascadereservations-del.github.io/Cascade-Staff}"
start=$SECONDS
get() { curl -fsS --max-time 15 -H 'Cache-Control: no-cache' "$URL/$1?t=$(date +%s)" 2>/dev/null; }
while :; do
  # No grep -q here: it stops reading at the first match, curl then fails, and pipefail calls a live app not live.
  # Whole names only: v16 must not pass for v162, nor 3.11.1 for 3.11.16.
  if get sw.js | grep -E "(^|[^A-Za-z0-9-])${SHELL_NAME//./\\.}([^0-9]|$)" >/dev/null && get app.js | grep -E "(^|[^0-9.])${VERSION//./\\.}([^0-9.]|$)" >/dev/null; then
    echo "live: $VERSION, $SHELL_NAME, after $((SECONDS - start)) seconds"; exit 0
  fi
  if (( SECONDS - start >= LIMIT )); then echo "NOT live after $LIMIT seconds: look at the Pages run of cascade-staff on GitHub before anything else" >&2; exit 1; fi
  sleep "${CASCADE_WAIT_STEP:-5}"
done
