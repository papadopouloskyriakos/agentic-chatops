#!/usr/bin/env bash
# mempal-session-save.sh fires once per 15 messages the person typed, not per tool call.
set -u
export QA_SUITE_NAME="session-save-hook"
source "$(dirname "${BASH_SOURCE[0]}")/../lib/assert.sh"
HOOK="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/hooks/mempal-session-save.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export MEMPAL_STATE_DIR="$T/state"; unset MEMPAL_SAVE_INTERVAL

tr_() {  # <typed> <tool results> <hook feedback>
  python3 - "$@" >"$T/t.jsonl" <<'P'
import json, sys
typed, tools, hooks = map(int, sys.argv[1:])
e = lambda c, **k: print(json.dumps(dict(type="user", message=dict(role="user", content=c), **k)))
for i in range(typed): e(f"question {i}")
for i in range(tools): e([dict(type="tool_result", tool_use_id="x", content="out")])
for i in range(hooks): e("Stop hook feedback:\nAUTO-SAVE", isMeta=True)
P
}
run() { printf '{"session_id":"s","transcript_path":"%s","stop_hook_active":%s}' "$T/t.jsonl" "${1:-false}" | bash "$HOOK"; }
verdict() { case "$1" in *'"block"'*) echo block;; '{}') echo allow;; *) echo "other: $1";; esac; }

start_test "tool_results_and_hook_feedback_do_not_count"
rm -rf "$T/state"; tr_ 3 200 10; assert_eq allow "$(verdict "$(run)")"
end_test
start_test "fires_at_15_typed_messages_then_waits_for_15_more"
rm -rf "$T/state"; tr_ 14 5 0; assert_eq allow "$(verdict "$(run)")" "14"
tr_ 15 5 0; assert_eq block "$(verdict "$(run)")" "15"
tr_ 29 90 1; assert_eq allow "$(verdict "$(run)")" "29"
tr_ 30 90 1; assert_eq block "$(verdict "$(run)")" "30"
end_test
start_test "old_too_high_save_point_is_reset"
rm -rf "$T/state"; mkdir -p "$T/state"; echo 289 >"$T/state/s_last_save"; tr_ 20 0 0
assert_eq allow "$(verdict "$(run)")" "reset"; tr_ 35 0 0; assert_eq block "$(verdict "$(run)")" "15 later"
end_test
start_test "never_blocks_twice_in_a_row"
rm -rf "$T/state"; tr_ 40 0 0; assert_eq allow "$(verdict "$(run true)")"
end_test
