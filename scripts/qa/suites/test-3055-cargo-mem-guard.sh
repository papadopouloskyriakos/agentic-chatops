#!/bin/bash
# test-3055-cargo-mem-guard.sh — cargo guard on nl-claude01 (IFRNLLEI01PRD-3055).
# Hermetic: fake cargo, file:// metrics, lock in a mktemp dir.
set -u
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
source "$REPO_ROOT/scripts/qa/lib/assert.sh"
export QA_SUITE_NAME="test-3055-cargo-mem-guard"
G="$REPO_ROOT/scripts/cargo-mem-guard.sh"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
printf '#!/bin/sh\necho "REAL $*"\nsleep "${FAKE_SLEEP:-0}"\nexit "${FAKE_RC:-0}"\n' > "$TMP/cargo"; chmod +x "$TMP/cargo"
echo "node_memory_MemAvailable_bytes 2.VMID_REDACTEDe+10" > "$TMP/m"   # 20 GB
export CARGO_REAL="$TMP/cargo" CARGO_LOCK="$TMP/lock" CARGO_MEM_URL="file://$TMP/m" CARGO_WAIT_SECS=0
unset CARGO_MEM_GUARD_HELD CARGO_NEED_GB

run() { out=$("$@" 2>&1); rc=$?; }

start_test "unguarded_passthrough"
run env CARGO_NEED_GB=999 "$G" --version; assert_eq "0:REAL --version" "$rc:$out"
end_test

start_test "enough_memory_runs_and_keeps_exit_code"
run env FAKE_RC=7 "$G" --color never build -j 2; assert_eq "7:REAL --color never build -j 2" "$rc:$out"
end_test

start_test "low_memory_refused"
run env CARGO_NEED_GB=21 "$G" +nightly test; assert_eq "75" "$rc"; assert_contains "$out" "REFUSED"
end_test

start_test "unreadable_metric_refused"
run env CARGO_MEM_URL="file://$TMP/none" "$G" build; assert_eq "75" "$rc"; assert_contains "$out" "cannot read"
end_test

start_test "second_build_blocked_by_first"
FAKE_SLEEP=3 "$G" build >/dev/null 2>&1 & sleep 1
run "$G" build; assert_eq "75" "$rc"; assert_contains "$out" "other build"
wait
end_test
