#!/usr/bin/env bash
# sync-live-checkout.py: merged changes reach the live folder, and no local work is ever lost.
set -u
export QA_SUITE_NAME="live-checkout-sync"
source "$(dirname "${BASH_SOURCE[0]}")/../lib/assert.sh"
SYNC="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/sync-live-checkout.py"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export GATEWAY_REPO="$T/live" LIVE_CHECKOUT_PROM="$T/out.prom"

fresh() {  # a live clone one commit behind origin/main
  rm -rf "$T/origin" "$T/live" "$T/dev"
  git init -q -b main "$T/dev"; mkdir -p "$T/dev/wiki" "$T/dev/scripts"
  (cd "$T/dev"; echo 1 >a; echo 1 >b; echo 1 >wiki/x; git add -A; git commit -qm one)
  git clone -q --bare "$T/dev" "$T/origin"; git clone -q "$T/origin" "$T/live"
  (cd "$T/dev"; echo 2 >a; echo 2 >wiki/x; echo 2 >new; git add -A; git commit -qm two; git push -q "$T/origin" main)
}
run() { python3 "$SYNC" "$@" 2>&1; }
metric() { sed -n "s/^$1{.*} //p" "$T/out.prom"; }

start_test "clean_folder_is_updated"
fresh; run >/dev/null
assert_eq "2 2" "$(cat "$T/live/a" "$T/live/new" | xargs)" "merged change arrived"
assert_eq "0" "$(metric iac_checkout_behind_commits)" "behind 0"
end_test

start_test "local_edit_to_the_same_file_blocks_and_survives"
fresh; echo mine >"$T/live/a"; out="$(run)"
assert_eq "mine" "$(cat "$T/live/a")" "edit kept"
assert_contains "$out" "BLOCKED by a local edit: a" "reported"
assert_eq "1" "$(metric live_checkout_sync_blocked_files)" "metric"
end_test

start_test "staged_and_untracked_work_also_blocks"
fresh; echo mine >"$T/live/a"; git -C "$T/live" add a; echo mine >"$T/live/new"; run >/dev/null
assert_eq "mine mine" "$(cat "$T/live/a" "$T/live/new" | xargs)" "both kept"
end_test

start_test "unrelated_local_edit_is_kept_and_update_goes_through"
fresh; echo mine >"$T/live/b"; run >/dev/null
assert_eq "2 mine" "$(cat "$T/live/a" "$T/live/b" | xargs)" "updated, edit kept"
assert_eq "1" "$(metric iac_checkout_dirty)" "counted as uncommitted"
end_test

start_test "generated_file_gives_way_and_copied_change_is_absorbed"
fresh; echo regen >"$T/live/wiki/x"; echo 2 >"$T/live/a"; echo 2 >"$T/live/new"; run >/dev/null
assert_eq "2 2 2" "$(cat "$T/live/wiki/x" "$T/live/a" "$T/live/new" | xargs)" "on main"
assert_eq "0" "$(metric iac_checkout_dirty)" "clean"
end_test

start_test "branch_without_own_commits_returns_to_main"
fresh; git -C "$T/live" checkout -q -b side; run >/dev/null
assert_eq "1" "$(metric iac_checkout_on_default_branch)" "back on main"
assert_eq "2" "$(cat "$T/live/a")" "and updated"
end_test

start_test "branch_with_own_commits_is_left_alone"
fresh; (cd "$T/live"; git checkout -q -b side; echo w >w; git add w; git commit -qm w); run >/dev/null
assert_eq "0" "$(metric iac_checkout_on_default_branch)" "reported"
assert_eq "w" "$(cat "$T/live/w")" "work kept"
end_test

start_test "hook_refuses_commits_in_live_folder_only"
fresh; run >/dev/null; echo z >"$T/live/z"; git -C "$T/live" add z
git -C "$T/live" commit -qm z >/dev/null 2>&1; assert_eq "1" "$?" "refused in the live folder"
git -C "$T/live" worktree add -q -b wt "$T/wt" origin/main; echo z >"$T/wt/z"; git -C "$T/wt" add z
git -C "$T/wt" commit -qm z >/dev/null 2>&1; assert_eq "0" "$?" "allowed in a worktree"
git -C "$T/live" worktree remove --force "$T/wt"
end_test

start_test "check_changes_nothing"
fresh; run --check >/dev/null
assert_eq "1" "$(cat "$T/live/a")" "not updated"
end_test
