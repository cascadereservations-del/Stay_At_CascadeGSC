# A database release in two halves

Everything that can stop a release and changes nothing live runs **before** the owner is asked. The yes then starts only the part that changes something.
This page is the order of work. The rules for the database change itself stay in [database-release.md](database-release.md).

## Why (measured)

| Release | Owner's yes to live | Stopped after the yes by | Would show before the yes |
|---|---|---|---|
| Staff 3.11.10, 24 Dec 2026 | 62 min | the release checker refused a DELETE | in the online checks, on the first push |
| Staff 3.11.12, 25 Dec 2026 | 1 h 51 min | a hung backup, a wrong check in the practice run, the wrong GitHub account | in the first half |
| Staff 3.11.15, 25 Dec 2026 | 1 h 22 min | a function's version number had moved; its code had not | in the first half, and code is compared now, not numbers |
| Staff 3.11.16, 25 Dec 2026 | two extra runs, each on its own permission | two sign-in settings missing in the checker's list; then a live database change whose file was not in main | in ONE run: every section runs to its end and lists every difference |
| the same, third run | caught by the practice run, as meant | two live functions hold Windows line endings, the undo writes plain ones | the early checks refuse a comparison that counts line endings |

In 3.11.15 the steps that changed something live took 9 min 29 s (13:41:50 to 13:51:19).

## First half: before the yes (nothing live changes)

1. Every pull request is up to date with what is live, and its online checks are green. `check-release-contracts.mjs` is one of them.
2. Write the plan file (`scripts/release/plan.example.json`) and the RUN file on the release branch.
   Start every run, the merges included, with `export GH_TOKEN="$(gh auth token --user cascadereservations-del)"`: other work on the same computer can make another
   GitHub account the active one at any moment. The early checks do this for themselves. Use fresh worktrees: an old one keeps the line endings it was made with.
3. `SOL_DIR=<functions worktree> DB_DIR=<database worktree> bash scripts/release/early-checks.sh <plan.json>`. About 2 minutes, plus about 10 seconds a function.
   It lists every difference and never ends at the first: settle them all, then run it once more. It also reads, without changing anything, the live list of
   database changes against the files here, and the plan's `state` file against the lines it must read. Do not write "no later change" in a RUN or state file: a later number
   that is live is no stop as long as its file is here, and this comparison is the one that checks it.
4. Snapshot and the structure (`scripts/release/structure.sql`, one line for each object), saved as `before`. After an undo, `diff` names what is not back.
5. Backup, restore proof and practice run, including the rehearsed undo and applying it a second time.
6. A stop here costs nobody anything: fix it and start again at 1.
7. Ask the owner, with: what changes, what the practice run showed, how long the live half takes, and how it is undone.

**How long the first half stays good:** until a pinned commit, a live branch, the structure or a switch changes, and 24 hours at most. The backup is
stricter: `fill-restore-point.mjs` refuses one older than 60 minutes, and that rule stays.

**A live database change gets its file on main the same day**, also a small repair: until then every release stops on it. New changes take a number above the
highest one that is live or in main. A draft with a lower number may still go live after it (the apply script goes by what is not live yet), but the online rebuild
replays by number, so check that neither change needs the other.

**A known difference in a live function** stops the early checks on purpose. Clear it before the first half by deploying that function from the repository, on the owner's yes.

## Second half: after the yes

1. Backup older than 60 minutes: take a fresh one with its restore proof (about 12 minutes on the laptop's line, 25 Dec), then stamp it. When the change constrains or
   rewrites rows that exist (a unique index, NOT NULL, a backfill), practise applying it once on this fresh copy: a booking made since can break what worked yesterday.
2. `early-checks.sh` again with the same plan, and the structure again, right before step 3: it must equal `before`. Different: stop, back to the first half.
3. Functions, database, merges, in the order the RUN file gives, every merge with `--match-head-commit`. Stop at the first failure; undo what is live, last part first.
4. `bash scripts/release/wait-for-app.sh <version> <shell>`. It reads the live files. Never wait on `pages/builds/latest`, and never treat a cut-off loop as a failure.
5. The after-checks. A difference made by a person using the app in those minutes is named, not undone.

Say when the live half starts, so nobody changes a stay or a code during it.
