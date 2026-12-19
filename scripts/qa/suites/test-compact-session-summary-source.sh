#!/usr/bin/env bash
# compact-session-summary.py must summarise the session it is asked about, never another one.
# Before 12 Dec 2026 an interactive session (cli-<uuid>) never matched /tmp/claude-run-*<id>*.jsonl,
# so the script fell back to the newest gateway run log of ANY session and wrote that into memory
# under the interactive session's name. Runs against a temp HOME and temp run-log dir only.
set -u
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=../lib/assert.sh
source "$REPO_ROOT/scripts/qa/lib/assert.sh"

export QA_SUITE_NAME="compact-session-summary-source"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
UUID="aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"
MEM="$TMP/home/.claude/projects/-home-app-user-gitlab-n8n-claude-gateway/memory"
mkdir -p "$TMP/home/.claude/projects/proj" "$MEM" "$TMP/run" "$TMP/state"
turn() { printf '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"confidence: 0.9 %s"}]}}\n' "$1"; }
OWN="$TMP/home/.claude/projects/proj/$UUID.jsonl"
turn MARKER_OWN > "$OWN"
turn MARKER_DECOY > "$TMP/run/claude-run-MESHSAT-702.jsonl"     # newest unrelated gateway run
turn MARKER_ISSUE1 > "$TMP/run/claude-run-IFRNLLEI01PRD-1.jsonl"
turn MARKER_ISSUE12 > "$TMP/run/claude-run-IFRNLLEI01PRD-12.jsonl"
touch "$TMP/run/claude-run-MESHSAT-702.jsonl"
S="$REPO_ROOT/scripts/compact-session-summary.py"
run() { HOME="$TMP/home" CLAUDE_RUN_LOG_DIR="$TMP/run" TRANSCRIPT_INGEST_EXCLUDE="$TMP/none" python3 "$S" "$@" 2>&1; }

start_test "cli_session_finds_its_own_transcript"
  out=$(run "cli-$UUID")
  assert_contains "$out" "MARKER_OWN"
  assert_not_contains "$out" "MARKER_DECOY"
end_test

start_test "source_option_wins"
  out=$(run "cli-$UUID" --source "$TMP/run/claude-run-IFRNLLEI01PRD-1.jsonl")
  assert_contains "$out" "MARKER_ISSUE1"
  assert_not_contains "$out" "MARKER_OWN"
end_test

start_test "no_fallback_to_another_session"
  out=$(run "cli-ffffffff-0000-0000-0000-000000000000" --inject)
  assert_contains "$out" "No JSONL found"
  assert_not_contains "$out" "MARKER_DECOY"
  assert_eq 0 "$(find "$MEM" -name 'session_summary_*' | wc -l)" "summary written for a session with no transcript"
end_test

start_test "gateway_issue_exact_name_only"
  out=$(run "IFRNLLEI01PRD-1")
  assert_contains "$out" "MARKER_ISSUE1"
  assert_not_contains "$out" "MARKER_ISSUE12"
end_test

start_test "inject_writes_own_content_under_own_name"
  run "cli-$UUID" --inject >/dev/null
  f="$MEM/session_summary_cli-${UUID:0:16}.md"
  assert_eq 1 "$(ls "$f" 2>/dev/null | wc -l)" "summary file missing"
  assert_contains "$(cat "$f" 2>/dev/null)" "MARKER_OWN"
  rm -f "$MEM"/session_summary_*
end_test

start_test "precompact_hook_passes_its_transcript"
  out=$(printf '{"session_id":"%s","transcript_path":"%s"}' "$UUID" "$OWN" | \
        HOME="$TMP/home" GATEWAY_DB="$TMP/gateway.db" GATEWAY_REPO="$REPO_ROOT" MEMPAL_STATE_DIR="$TMP/state" \
        CLAUDE_RUN_LOG_DIR="$TMP/run" TRANSCRIPT_INGEST_EXCLUDE="$TMP/none" \
        bash "$REPO_ROOT/scripts/hooks/mempal-precompact.sh")
  assert_not_contains "$out" 'block'
  assert_eq '{}' "$out" "hook must let compaction run"
  f="$MEM/session_summary_cli-${UUID:0:16}.md"
  assert_contains "$(cat "$f" 2>/dev/null)" "MARKER_OWN"
  assert_not_contains "$(cat "$f" 2>/dev/null)" "MARKER_DECOY"
end_test
