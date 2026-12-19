#!/usr/bin/env python3
"""Keep the live claude-gateway checkout on main and up to date.

Scheduled jobs, hooks and Claude sessions run straight from this folder, so a merged change only
takes effect once the folder has it. Until 2026-12-16 nothing did that: the folder sat on a feature
branch for five months, 279 commits behind, with fixes that existed nowhere else.

Every run: fetch, then fast-forward main. It never discards work:
  * generated files (lib/generated_paths.py) give way to main, their job rebuilds them;
  * a local edit that already equals main is absorbed;
  * any other local edit to a file main also changed stops the update, and is reported;
  * on another branch it only returns to main when that branch has nothing of its own.

Metrics reuse the iac_checkout_* names, so the deployed IaCCheckout* alerts cover this folder:
off main for 6 h, or uncommitted work for 24 h. Local git only: not gated by the master switch.
  --check   report, change nothing
  --install-hook   install the pre-commit hook that refuses commits in the live folder
"""
import argparse
import fcntl
import os
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "lib"))
from generated_paths import is_generated  # noqa: E402

REPO = os.environ.get("GATEWAY_REPO", "/app/claude-gateway")
PROM = os.environ.get("LIVE_CHECKOUT_PROM",
                      "/var/lib/node_exporter/textfile_collector/live_checkout_sync.prom")
LABEL = "n8n/claude-gateway"
# Long-running services keep the old code until they restart.
SERVICES = {"paging-bridge.service": ("scripts/paging-bridge.py", "scripts/lib/ntfy.py")}

HOOK = """#!/bin/sh
# Installed by scripts/sync-live-checkout.py --install-hook (shared by all worktrees of this repo).
if [ "$(git rev-parse --show-toplevel)" = "{repo}" ]; then
  echo "Refused: this is the live folder, it must stay on main." >&2
  echo "Work in a worktree: git worktree add -b <branch> ~/worktrees/claude-gateway/<name> origin/main" >&2
  exit 1
fi
"""


def git(*args, check=True, raw=False):
    r = subprocess.run(["git", "-C", REPO, "-c", "core.quotepath=off", *args],
                       capture_output=True, timeout=120)
    if check and r.returncode:
        raise RuntimeError(f"git {args[0]}: {r.stderr.decode(errors='replace').strip()[:300]}")
    return r.stdout if raw else r.stdout.decode(errors="replace").strip()


def names(*args):
    return {p for p in git(*args, "-z", raw=True).decode(errors="surrogateescape").split("\0") if p}


def local_changes():
    """Every path that differs from HEAD, staged or not, plus untracked files."""
    return names("diff", "--name-only", "--no-renames", "HEAD") | names("ls-files", "-o", "--exclude-standard")


def equals_main(path):
    """True when the live file is identical to main's, or both have no such file."""
    full = os.path.join(REPO, path)
    want = git("rev-parse", "-q", "--verify", f"origin/main:{path}", check=False)
    if not os.path.lexists(full):
        return not want
    if os.path.islink(full) or not os.path.isfile(full) or not want:
        return False
    return git("hash-object", f"--path={path}", full) == want


def restore_head(path):
    """Put one file back to HEAD so the fast-forward can carry it to main."""
    git("reset", "-q", "HEAD", "--", path, check=False)
    if git("ls-tree", "HEAD", "--", path):
        git("checkout", "-q", "HEAD", "--", path)
    elif os.path.lexists(os.path.join(REPO, path)):
        os.unlink(os.path.join(REPO, path))


def sync(check):
    """Returns (blocked paths, files updated)."""
    git("fetch", "-q", "origin", "main")
    if git("rev-parse", "--abbrev-ref", "HEAD") != "main":
        own = int(git("rev-list", "--count", "origin/main..HEAD"))
        if check or own or any(not is_generated(p) for p in local_changes()):
            return [], []
        for p in local_changes():
            restore_head(p)
        git("checkout", "-q", "main")
    if git("rev-list", "--count", "origin/main..HEAD") != "0":
        return [], []  # commits on the live main: a person has to look
    incoming = names("diff", "--name-only", "--no-renames", "HEAD", "origin/main")
    if not incoming:
        return [], []
    overlap = sorted(local_changes() & incoming)
    blocked = [p for p in overlap if not is_generated(p) and not equals_main(p)]
    if blocked or check:
        return blocked, []
    for p in overlap:
        restore_head(p)
    git("merge", "-q", "--ff-only", "origin/main")
    return [], sorted(incoming)


def restart_services(updated):
    env = dict(os.environ, XDG_RUNTIME_DIR=f"/run/user/{os.getuid()}")
    for unit, files in SERVICES.items():
        if set(files) & set(updated):
            r = subprocess.run(["systemctl", "--user", "restart", unit], env=env, capture_output=True, text=True)
            print(f"restart {unit}: {'ok' if r.returncode == 0 else r.stderr.strip()}")


def write_metrics(ok, blocked):
    branch = git("rev-parse", "--abbrev-ref", "HEAD")
    work = sorted(p for p in local_changes() if not is_generated(p))
    m = [
        ("iac_checkout_on_default_branch", "Live IaC checkout is on the default branch (1) or drifted (0).",
         f',branch="{branch}"', int(branch == "main")),
        ("iac_checkout_behind_commits", "Commits the live IaC checkout is behind origin/<default>.", "",
         git("rev-list", "--count", "HEAD..origin/main")),
        ("iac_checkout_ahead_commits", "Un-pushed commits on the current branch (blocks auto-heal when >0).", "",
         git("rev-list", "--count", "origin/main..HEAD")),
        ("iac_checkout_dirty", "Uncommitted files in the live IaC checkout (0=clean).", "", len(work)),
        ("live_checkout_sync_blocked_files", "Local edits that stop the live folder from updating.", "", len(blocked)),
        ("live_checkout_sync_ok", "Last run finished without an error.", "", int(ok)),
        ("live_checkout_sync_last_run_timestamp_seconds", "Last run.", "", int(time.time())),
    ]
    body = "".join(f'# HELP {n} {h}\n# TYPE {n} gauge\n{n}{{repo="{LABEL}"{x}}} {v}\n' for n, h, x, v in m)
    fd, tmp = tempfile.mkstemp(dir=os.path.dirname(PROM))
    with os.fdopen(fd, "w") as fh:
        fh.write(body)
    os.chmod(tmp, 0o644)
    os.replace(tmp, PROM)
    return branch, work


def install_hook():
    path = os.path.join(REPO, git("rev-parse", "--git-common-dir"), "hooks", "pre-commit")
    want = HOOK.format(repo=os.path.realpath(REPO))
    if os.path.exists(path):
        have = open(path).read()
        if have == want:
            return
        if "sync-live-checkout.py" not in have:
            raise RuntimeError("another pre-commit hook exists; not replacing it")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as fh:
        fh.write(want)
    os.chmod(path, 0o755)
    print("pre-commit hook installed")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--check", action="store_true")
    ap.add_argument("--install-hook", action="store_true")
    a = ap.parse_args()
    lock = open(os.path.join(REPO, git("rev-parse", "--git-common-dir"), "live-checkout-sync.lock"), "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        print("another run is active")
        return 0
    ok, blocked, updated = True, [], []
    try:
        if a.install_hook or not a.check:
            install_hook()
        blocked, updated = sync(a.check)
    except (RuntimeError, OSError, subprocess.TimeoutExpired) as e:
        ok = False
        print(f"ERROR {e}", file=sys.stderr)
    if updated:
        print(f"updated {len(updated)} files to {git('rev-parse', '--short', 'HEAD')}")
        restart_services(updated)
    for p in blocked:
        print(f"BLOCKED by a local edit: {p}")
    branch, work = write_metrics(ok, blocked)
    print(f"branch={branch} behind={git('rev-list', '--count', 'HEAD..origin/main')} uncommitted={len(work)}")
    for p in work[:20]:
        print(f"  uncommitted: {p}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
