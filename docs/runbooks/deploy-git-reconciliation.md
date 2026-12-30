# Live folder and main

Scheduled jobs, hooks, the paging bridge and Claude sessions run straight from
`/app/claude-gateway` on nl-claude01. That folder stays on `main`.

## How a change goes live

1. `git worktree add -b <branch> ~/worktrees/claude-gateway/<name> origin/main`, edit, commit, MR, merge.
2. `scripts/sync-live-checkout.py` (Cronicle `live-checkout-sync`, every 10 minutes) fast-forwards the live
   folder and restarts `paging-bridge` if its code changed. Run it by hand to skip the wait.

A pre-commit hook refuses commits in the live folder. Worktrees are not affected.

## What the sync does with local changes

| Local change | Result |
|---|---|
| Generated file (`scripts/lib/generated_paths.py`) | Main wins when it has a newer one; the job rebuilds it |
| Same content as main | Absorbed |
| Other edit, file unchanged on main | Kept, counted as uncommitted |
| Other edit, file also changed on main | **The update stops**, the edit is kept |
| Other branch or own commits | Nothing is touched |

## Alerts

The job writes `live_checkout_sync.prom` with `repo="n8n/claude-gateway"`, so the deployed alerts cover it:
`IaCCheckoutStrandedOffMain` (off main for 6 h) and `IaCCheckoutDirtyStale` (uncommitted work for 24 h, which
includes every blocked update). If the job itself stops, the component registry reports it as dark.

## Fixing a blocked or dirty folder

REDACTED scripts/sync-live-checkout.py --check` lists the files. For each one, look up its live-only lines in
`git log origin/main -p -- <file>`. Found there: old text, `git checkout HEAD -- <file>`. Not found: real work,
put it on main through a worktree and an MR first, then run the sync.

## Background: the 2026-12-16 reconciliation

The folder had sat on feature branches since June: 49 commits ahead of main and 279 behind. Live-only fixes
(public chaos-drill limits, shadow-log redaction, paging once per episode, session limits) were put on main, the
retired Renovate lane was removed from main, and the folder was moved to `main`. The old state is in the local
ref `refs/backup/live-tree-20261216`. ⛔ Never push that ref: it contains credentials.
