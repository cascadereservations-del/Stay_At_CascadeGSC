#!/usr/bin/env bash
# Everything that can stop a release before it touches anything live, in one command of about 2 minutes. Read-only: it changes nothing here, on GitHub,
# on the backup host or in production. Run it BEFORE asking the owner for the yes, and once more right after the yes (docs/runbooks/release-in-two-halves.md).
#   bash scripts/release/early-checks.sh <plan.json>
# Env: SOL_DIR  a worktree of the functions branch as it is live now; needed when the plan names functions
#      DB_DIR   the worktree that holds the release files (default: this repository)
#      CASCADE_SSH_HOST, CASCADE_SSH_BIN, CASCADE_SUPABASE_URL_FILE, CASCADE_SUPABASE_PASSPHRASE_FILE: as in the backup script
# Prints one line per check, then EARLY CHECKS OK or EARLY CHECKS STOP. Never prints a secret, only Set or Not set.
# What each check is there for (all three stopped or slowed a release after the owner's yes, 24 and 25 Dec 2026): the release checker, the GitHub
# account and the backup host. Functions are compared by CODE: a version number also rises when a secret changes, so it proves nothing.
set -uo pipefail
PLAN="${1:?usage: early-checks.sh <plan.json>}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DB_DIR="${DB_DIR:-$HERE}"
OWNER=cascadereservations-del
REF=qkgfhsdppslwunarczeq
SSH_HOST="${CASCADE_SSH_HOST:-alfred}"
SSH_BIN="${CASCADE_SSH_BIN:-}"
if [[ -z "$SSH_BIN" ]]; then
  if [[ -x /c/Windows/System32/OpenSSH/ssh.exe ]]; then SSH_BIN=/c/Windows/System32/OpenSSH/ssh.exe; else SSH_BIN=ssh; fi
fi
bad=0
ok()   { echo "ok      $1"; }
no()   { echo "NOT OK  $1"; bad=1; }
need() { if [[ "$2" == "$3" ]]; then ok "$1"; else no "$1: is ${2:-unreadable}, expected $3"; fi; }
gha()  { timeout 30 gh api "$@" 2>/dev/null </dev/null | tr -d '\r'; }

[[ -s "$PLAN" ]] || { echo "no plan file at $PLAN" >&2; exit 2; }
# One line per item, tab separated. A plan that does not parse, or pins nothing, is a stop, never an empty pass.
items="$(node -e '
  const p = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8").replace(/^\uFEFF/, ""));
  const out = [];
  for (const x of p.pins ?? []) {
    for (const k of ["repo", "pr", "head", "base", "base_sha"]) if (!x[k]) throw new Error("a pin has no " + k);
    if (!/^[0-9a-f]{40}$/.test(x.head) || !/^[0-9a-f]{40}$/.test(x.base_sha)) throw new Error("pins need full 40-character commits");
    out.push(["pin", x.repo, x.pr, x.head, x.base, x.base_sha]);
  }
  if (!out.length) throw new Error("the plan pins no pull request");
  for (const x of p.contracts ?? []) out.push(["contract", x]);
  for (const x of p.functions ?? []) out.push(["function", x]);
  for (const x of p.secrets ?? []) out.push(["secret", x]);
  process.stdout.write(out.map((r) => r.join("\t")).join("\n") + "\n");
' "$PLAN" 2>&1)" || { echo "the plan file cannot be used: $(grep -m1 Error <<<"$items")" >&2; echo 'EARLY CHECKS STOP: nothing was changed'; exit 2; }
of() { awk -F'\t' -v k="$1" '$1 == k { $1 = ""; sub(/^[ \t]+/, ""); print }' OFS='\t' <<<"$items"; }

echo '--- tools and accounts'
for t in gh node openssl timeout; do command -v "$t" >/dev/null && ok "$t is here" || no "$t is missing"; done
while read -r repo; do
  need "GitHub account can merge in $repo" "$(gha "repos/$OWNER/$repo" --jq .permissions.push)" true
done < <(of pin | cut -f1 | sort -u)

echo '--- pull requests'
while IFS=$'\t' read -r repo pr head base base_sha; do
  [[ -n "$repo" ]] || continue
  R="repos/$OWNER/$repo"; name="$repo #$pr"
  # GitHub works out "mergeable" only when asked: the first answer can be null.
  for try in 1 2 3; do
    IFS=$'\t' read -r state gh_head gh_base mergeable < <(gha "$R/pulls/$pr" --jq '[.state, .head.sha, .base.ref, (.mergeable | tostring)] | @tsv')
    [[ "${mergeable:-}" == null && $try -lt 3 ]] || break
    sleep 3
  done
  need "$name is open" "${state:-}" open
  need "$name head" "${gh_head:-}" "$head"
  need "$name goes into $base" "${gh_base:-}" "$base"
  need "$name merges without a conflict" "${mergeable:-}" true
  need "$name: $base has not moved" "$(gha "$R/branches/$base" --jq .commit.sha)" "$base_sha"
  need "$name holds everything that is live in $base (commits behind)" "$(gha "$R/compare/$base_sha...$head" --jq .behind_by)" 0
  runs="$(gha "$R/commits/$head/check-runs?per_page=100" --jq '.check_runs[] | "\(.name): \(.status) \(.conclusion)"')"
  left="$(grep -vE ': completed (success|skipped|neutral)$' <<<"$runs" | grep . | tr '\n' ';')"
  if [[ -n "$runs" && -z "$left" ]]; then ok "$name online checks: all $(grep -c . <<<"$runs") passed"; else no "$name online checks: ${left:-none ran}"; fi
done < <(of pin)

mapfile -t contracts < <(of contract | grep .)
if [[ ${#contracts[@]} -gt 0 ]]; then
  echo '--- database change'
  for c in "${contracts[@]}"; do
    if out="$(node "$HERE/scripts/migrations/verify-expand-contract.mjs" --root "$DB_DIR" --release "$DB_DIR/$c" 2>&1)"; then ok "$c passes the release checker"
    else no "$c: $(head -3 <<<"$out" | tr '\n' ' ')"; fi
  done

  echo '--- backup host and keys'
  # The backup and the practice run each need their own pinned database image on the host.
  images="$(cd "$HERE" && sed -nE 's/^PG_IMAGE_ID=(sha256:[0-9a-f]{64}).*/\1/p' scripts/recovery/p5/supabase-backup-over-alfred.sh scripts/recovery/p6/migration-rehearsal-on-host.sh | sort -u | tr '\n' ' ')"
  if [[ "$(MSYS_NO_PATHCONV=1 timeout 40 "$SSH_BIN" -n -o BatchMode=yes -o ConnectTimeout=15 "$SSH_HOST" "docker image inspect $images >/dev/null 2>&1 && echo ready" 2>/dev/null | tr -d '\r')" == ready ]]; then ok "$SSH_HOST answers and has the database images"
  else no "$SSH_HOST does not answer within 40 seconds, or its database images are missing"; fi
  for f in "${CASCADE_SUPABASE_URL_FILE:-$HOME/Cascade-Secrets/supabase-production-db-url.txt}" "${CASCADE_SUPABASE_PASSPHRASE_FILE:-$HOME/Cascade-Secrets/supabase-backup-passphrase.txt}"; do
    [[ -s "$f" ]] && ok "$(basename "$f"): Set" || no "$(basename "$f"): Not set"
  done
fi

mapfile -t secrets < <(of secret | grep .)
if [[ ${#secrets[@]} -gt 0 ]]; then
  echo '--- secrets (names only)'
  names="$(timeout 90 supabase secrets list --project-ref "$REF" -o json 2>/dev/null </dev/null | node -e 'let s="";process.stdin.on("data",(d)=>s+=d).on("end",()=>{try{for(const x of JSON.parse(s.slice(s.indexOf("["))))console.log(x.name)}catch{}})')"
  [[ -n "$names" ]] || no 'Supabase did not list the secret names (signed out, or no answer in 90 seconds)'
  for s in "${secrets[@]}"; do grep -qxF "$s" <<<"$names" && ok "$s: Set" || no "$s: Not set"; done
fi

fns="$(of function | grep . | paste -sd, -)"
if [[ -n "$fns" ]]; then
  echo '--- live functions, compared by code'
  if [[ ! -f "${SOL_DIR:-}/scripts/check-deploy-drift.mjs" ]]; then no 'SOL_DIR is not a worktree of the functions branch, so the live code was not compared'
  else
    # Version numbers are read fresh and printed for the record only. The code decides: the same code goes on, other code stops.
    timeout 90 supabase functions list --project-ref "$REF" -o json 2>/dev/null </dev/null | node -e 'let s="";process.stdin.on("data",(d)=>s+=d).on("end",()=>{const want=process.argv[1].split(",");try{for(const f of JSON.parse(s.slice(s.indexOf("["))))if(want.includes(f.slug))console.log("        "+f.slug+" is version "+f.version+" now")}catch{console.log("        versions could not be read")}})' "$fns"
    said="$(mktemp)"
    if drift="$(cd "$SOL_DIR" && timeout 600 node scripts/check-deploy-drift.mjs --only "$fns" 2>"$said" </dev/null)"; then ok "live code is the repository's: $fns"
    else no "live code differs from the repository, or could not be read:"; grep -E '^!|^ {4}' <<<"$drift" || tail -n 2 "$said" | tr '\r' '\n' | tail -n 1; fi
    rm -f "$said"
  fi
fi

if [[ $bad -eq 0 ]]; then echo 'EARLY CHECKS OK'; else echo 'EARLY CHECKS STOP: nothing was changed'; exit 1; fi
