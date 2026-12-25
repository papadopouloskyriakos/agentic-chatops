#!/usr/bin/env bash
# Auto-memory index budget: scripts/check-memory-index-budget.sh + its PostToolUse hook.
set -u
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
source "$REPO_ROOT/scripts/qa/lib/assert.sh"
export QA_SUITE_NAME="memory-index-budget"
CHK="$REPO_ROOT/scripts/check-memory-index-budget.sh"
HOOK="$REPO_ROOT/scripts/hooks/memory-index-budget.sh"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
IDX="$TMP/.claude/projects/p/memory/MEMORY.md"; mkdir -p "$(dirname "$IDX")"
entry() { printf -- '- [Title %s](file_%s.md) — a short hook\n' "$1" "$1"; }

start_test "bash_syntax"
  bash -n "$CHK" || fail_test "bash -n check"
  bash -n "$HOOK" || fail_test "bash -n hook"
end_test

start_test "small_index_is_ok"
  for i in 1 2 3; do entry "$i"; done > "$IDX"
  out=$(bash "$CHK" --json "$IDX"); rc=$?
  assert_eq 0 "$rc" "exit"
  assert_contains "$out" '"state": "ok"' "ok state"
  assert_contains "$out" '"lines": 3' "lines counted"
end_test

start_test "long_line_is_warn_exit_0"
  { entry 1; printf -- '- [T](f.md) — %s\n' "$(head -c 250 /dev/zero | tr '\0' 'x')"; } > "$IDX"
  out=$(bash "$CHK" --json "$IDX"); rc=$?
  assert_eq 0 "$rc" "warn does not fail"
  assert_contains "$out" '"state": "warn"' "warn state"
  assert_contains "$out" '"long_line_numbers": [2]' "names the line"
end_test

start_test "line_length_counts_characters_not_bytes"
  printf -- '- [T](f.md) — %s\n' "$(printf '⛔%.0s' $(seq 1 150))" > "$IDX"
  out=$(bash "$CHK" --json "$IDX")
  assert_contains "$out" '"long_lines": 0' "150 three-byte characters are not a long line"
end_test

start_test "over_fail_bytes_exits_1"
  for i in $(seq 1 60); do entry "$i"; done > "$IDX"
  out=$(bash "$CHK" --json --warn 500 --fail 1000 "$IDX"); rc=$?
  assert_eq 1 "$rc" "exit 1"
  assert_contains "$out" '"state": "fail"' "fail state"
end_test

start_test "over_line_cap_exits_1"
  for i in $(seq 1 195); do echo "- x"; done > "$IDX"
  bash "$CHK" --json "$IDX" >/dev/null; assert_eq 1 "$?" "more than 190 lines fails"
end_test

start_test "missing_file_is_usage_error"
  bash "$CHK" "$TMP/nope.md" >/dev/null 2>&1; assert_eq 2 "$?" "exit 2"
end_test

start_test "hook_silent_for_other_files_and_ok_index"
  for i in 1 2 3; do entry "$i"; done > "$IDX"
  out=$(echo '{"tool_input":{"file_path":"/tmp/other.md"}}' | HOME="$TMP" bash "$HOOK"); rc=$?
  assert_eq 0 "$rc" "exit"; assert_eq "" "$out" "silent for another file"
  out=$(printf '{"tool_input":{"file_path":"%s"}}' "$IDX" | HOME="$TMP" bash "$HOOK")
  assert_eq "" "$out" "silent for an index within budget"
end_test

start_test "hook_reports_over_budget_index_and_never_fails"
  { entry 1; printf -- '- [T](f.md) — %s\n' "$(head -c 250 /dev/zero | tr '\0' 'x')"; } > "$IDX"
  out=$(printf '{"tool_input":{"file_path":"%s"}}' "$IDX" | HOME="$TMP" bash "$HOOK"); rc=$?
  assert_eq 0 "$rc" "exit 0"
  assert_contains "$out" '"hookEventName": "PostToolUse"' "PostToolUse output"
  assert_contains "$out" 'over budget (warn)' "message"
  echo 'not json' | HOME="$TMP" bash "$HOOK"; assert_eq 0 "$?" "bad input exits 0"
end_test

start_test "project_settings_wire_the_hook"
  assert_contains "$(cat "$REPO_ROOT/.claude/settings.json")" 'memory-index-budget.sh' "hook in .claude/settings.json"
end_test
