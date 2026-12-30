#!/usr/bin/env bash
# Sessions listed in ~/.claude/transcript-ingest-exclude are never copied into the gateway DB,
# the session archive or memory, by ANY writer: the nightly backfill already honoured the list,
# the PreCompact hook (archive + summary) and the SubagentStop diary hook did not (12 Dec 2026).
# Everything runs against a temp HOME, temp DB and temp exclude list: nothing touches live state.
set -u
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
# shellcheck source=../lib/assert.sh
source "$REPO_ROOT/scripts/qa/lib/assert.sh"

export QA_SUITE_NAME="transcript-ingest-exclude"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
UUID="11111111-2222-3333-4444-555555555555"
OTHER="99999999-8888-7777-6666-555555555555"
mkdir -p "$TMP/home/.claude/projects/p" "$TMP/home/.claude/projects/-home-app-user-gitlab-n8n-claude-gateway/memory" "$TMP/state"
JSONL="$TMP/home/.claude/projects/p/$UUID.jsonl"
printf '%s\n' '{"type":"user","message":{"role":"user","content":"secret session text"}}' \
              '{"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"reply"}]}}' > "$JSONL"
EXCL="$TMP/exclude"
echo "$JSONL" > "$EXCL"
DB="$TMP/gateway.db"
sqlite3 "$DB" "create table session_transcripts (id integer primary key, issue_id text, session_id text, chunk_index int, role text, content text, embedding text, source_file text, schema_version int)"
LIB="$REPO_ROOT/scripts/lib/transcript_exclude.py"
rows() { sqlite3 "$DB" "select count(*) from session_transcripts"; }

start_test "lib_matches_path_cli_id_and_bare_id"
  for ref in "$JSONL" "cli-$UUID" "$UUID"; do
    TRANSCRIPT_INGEST_EXCLUDE="$EXCL" python3 "$LIB" "$ref"
    assert_eq 0 $? "not excluded: $ref"
  done
end_test

start_test "lib_does_not_match_other_sessions"
  for ref in "cli-$OTHER" "/tmp/claude-run-IFRNLLEI01PRD-1.jsonl" "" "cli-"; do
    TRANSCRIPT_INGEST_EXCLUDE="$EXCL" python3 "$LIB" "$ref"
    assert_eq 1 $? "wrongly excluded: '$ref'"
  done
end_test

start_test "lib_missing_or_empty_list_excludes_nothing"
  TRANSCRIPT_INGEST_EXCLUDE="$TMP/nope" python3 "$LIB" "cli-$UUID"; assert_eq 1 $?
  : > "$TMP/empty"; TRANSCRIPT_INGEST_EXCLUDE="$TMP/empty" python3 "$LIB" "cli-$UUID"; assert_eq 1 $?
end_test

start_test "archive_skips_excluded_session"
  out=$(HOME="$TMP/home" GATEWAY_DB="$DB" TRANSCRIPT_INGEST_EXCLUDE="$EXCL" \
        python3 "$REPO_ROOT/scripts/archive-session-transcript.py" "cli-$UUID" --source "$JSONL" --no-embed 2>&1)
  assert_contains "$out" "transcript-ingest-exclude"
  assert_eq 0 "$(rows)" "rows written for an excluded session"
  assert_eq 0 "$(find "$TMP/home" -name '*.jsonl.gz' | wc -l)" "archive copy written"
end_test

start_test "archive_still_runs_for_other_sessions"
  out=$(HOME="$TMP/home" GATEWAY_DB="$DB" TRANSCRIPT_INGEST_EXCLUDE="$TMP/empty" \
        python3 "$REPO_ROOT/scripts/archive-session-transcript.py" "cli-$UUID" --source "$JSONL" --no-embed 2>&1)
  assert_not_contains "$out" "transcript-ingest-exclude"
end_test

start_test "summary_skips_excluded_session"
  out=$(HOME="$TMP/home" GATEWAY_DB="$DB" TRANSCRIPT_INGEST_EXCLUDE="$EXCL" \
        python3 "$REPO_ROOT/scripts/compact-session-summary.py" "cli-$UUID" --inject 2>&1)
  assert_eq 0 $?
  assert_contains "$out" "transcript-ingest-exclude"
  assert_eq 0 "$(find "$TMP/home" -name 'session_summary_*' | wc -l)" "summary written to memory"
end_test

start_test "precompact_hook_skips_excluded_session_and_never_blocks"
  sqlite3 "$DB" "delete from session_transcripts"
  out=$(printf '{"session_id":"%s","transcript_path":"%s"}' "$UUID" "$JSONL" | \
        HOME="$TMP/home" GATEWAY_DB="$DB" GATEWAY_REPO="$REPO_ROOT" MEMPAL_STATE_DIR="$TMP/state" \
        TRANSCRIPT_INGEST_EXCLUDE="$EXCL" bash "$REPO_ROOT/scripts/hooks/mempal-precompact.sh")
  assert_not_contains "$out" 'block'
  assert_eq '{}' "$out" "hook must let compaction run"
  assert_contains "$(cat "$TMP/state/hook.log")" "no archive, no summary"
  assert_not_contains "$(cat "$TMP/state/hook.log")" "Archiving transcript"
  assert_eq 0 "$(rows)" "hook wrote rows for an excluded session"
end_test

start_test "subagent_diary_hook_skips_excluded_session"
  out=$(printf '{"agent_type":"code-explorer","session_id":"%s","last_assistant_message":"%s"}' "$UUID" \
        "$(printf 'x%.0s' $(seq 1 100))" | GATEWAY_REPO="$REPO_ROOT" MEMPAL_STATE_DIR="$TMP/state" \
        TRANSCRIPT_INGEST_EXCLUDE="$EXCL" bash "$REPO_ROOT/scripts/hooks/mempal-subagent-diary.sh")
  assert_eq '{}' "$out"
  assert_contains "$(tail -1 "$TMP/state/hook.log")" "session in transcript-ingest-exclude"
end_test

start_test "backfill_still_uses_the_same_list"
  assert_contains "$(cat "$REPO_ROOT/scripts/backfill-cli-transcripts.sh")" "transcript-ingest-exclude"
end_test
