#!/usr/bin/env bash
# Auto-memory index budget (MEMORY.md).
#
# Claude Code loads only the first 200 lines or 25 KB of the auto-memory MEMORY.md at
# session start, whichever comes first; everything past the limit is dropped
# (https://code.claude.com/docs/en/memory.md, "How it works"). The index was trimmed by
# hand 13 times between August and December 2026 and grew back each time, because nothing
# measured it when it was written. This check measures it: bytes, lines, and index lines
# longer than the one-line entry length.
#
# Usage:
#   check-memory-index-budget.sh [--json] [--warn BYTES] [--fail BYTES] [FILE]
#   defaults: warn 20000, fail 24000 (env MEMORY_INDEX_WARN / MEMORY_INDEX_FAIL),
#   max 190 lines (MEMORY_INDEX_MAX_LINES), entry length 200 chars (MEMORY_INDEX_LINE_MAX).
#   FILE defaults to this repo's auto-memory index (env MEMORY_DIR overrides the directory).
#
# State: fail = over the fail bytes or the line cap (part of the index does not load, or is
# about to); warn = over the warn bytes or at least one line over the entry length; else ok.
# Exit 0 = ok or warn, 1 = fail, 2 = usage or file missing.
set -u
WARN="${MEMORY_INDEX_WARN:-20000}"
FAIL="${MEMORY_INDEX_FAIL:-24000}"
MAX_LINES="${MEMORY_INDEX_MAX_LINES:-190}"
LINE_MAX="${MEMORY_INDEX_LINE_MAX:-200}"
JSON=0
FILE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --json) JSON=1 ;;
    --warn) shift; WARN="${1:-}" ;;
    --fail) shift; FAIL="${1:-}" ;;
    -h|--help) sed -n '2,19p' "$0"; exit 0 ;;
    -*) echo "unknown option: $1" >&2; exit 2 ;;
    *) FILE="$1" ;;
  esac
  shift
done
[ -n "$FILE" ] || FILE="${MEMORY_DIR:-$HOME/.claude/projects/-home-app-user-gitlab-n8n-claude-gateway/memory}/MEMORY.md"
[ -f "$FILE" ] || { echo "no such file: $FILE" >&2; exit 2; }

python3 - "$FILE" "$WARN" "$FAIL" "$MAX_LINES" "$LINE_MAX" "$JSON" <<'PY'
import json, sys
path, warn, fail, max_lines, line_max, as_json = sys.argv[1], *map(int, sys.argv[2:7])
raw = open(path, "rb").read()
lines = raw.decode("utf-8", errors="replace").split("\n")
if lines and lines[-1] == "":
    lines.pop()
long_lines = [i + 1 for i, l in enumerate(lines) if len(l) > line_max]
size, n = len(raw), len(lines)
state = "ok"
if size > warn or long_lines:
    state = "warn"
if size > fail or n > max_lines:
    state = "fail"
if as_json:
    print(json.dumps({"path": path, "bytes": size, "lines": n, "long_lines": len(long_lines),
                      "long_line_numbers": long_lines[:20], "warn": warn, "fail": fail,
                      "max_lines": max_lines, "line_max": line_max, "state": state}))
else:
    print(f"{state.upper()}: {path}")
    print(f"  bytes {size} (warn >{warn}, fail >{fail}); lines {n} (fail >{max_lines}); "
          f"lines over {line_max} chars: {len(long_lines)}"
          + (f" (line numbers {', '.join(map(str, long_lines[:20]))})" if long_lines else ""))
    if state != "ok":
        print("  fix: one line per memory, move detail into the topic file, merge or drop stale entries")
sys.exit(1 if state == "fail" else 0)
PY
