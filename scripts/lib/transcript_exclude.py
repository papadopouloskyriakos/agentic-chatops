#!/usr/bin/env python3
"""Sessions that must never be copied into the gateway DB, the session archive or memory.

~/.claude/transcript-ingest-exclude lists one session per line: the session's JSONL path (what
backfill-cli-transcripts.sh matches) or its bare session id. Security sessions go there, because
session_transcripts feeds RAG and the wiki, and the wiki is published.

Every writer of session text must ask this module first: the nightly backfill, the PreCompact hook
(archive-session-transcript.py, compact-session-summary.py) and the SubagentStop diary hook.

    is_excluded(path_or_id, ...)   True if any reference names an excluded session
    python3 transcript_exclude.py REF...   exit 0 = excluded, 1 = not excluded
"""
import os
import sys

EXCLUDE_FILE = os.environ.get('TRANSCRIPT_INGEST_EXCLUDE',
                              os.path.expanduser('~/.claude/transcript-ingest-exclude'))


def _entries():
    try:
        with open(EXCLUDE_FILE, encoding='utf-8') as f:
            return {l.strip() for l in f if l.strip() and not l.lstrip().startswith('#')}
    except OSError:
        return set()


def session_key(ref):
    """'/x/<uuid>.jsonl', 'cli-<uuid>', '<uuid>' and '/tmp/claude-run-<ISSUE>.jsonl' -> the bare id."""
    base = os.path.basename(ref.strip())
    if base.endswith('.jsonl'):
        base = base[:-len('.jsonl')]
    for prefix in ('cli-', 'claude-run-'):
        if base.startswith(prefix):
            base = base[len(prefix):]
    return base


def is_excluded(*refs):
    entries = _entries()
    if not entries:
        return False
    keys = {k for k in map(session_key, entries) if k}
    for ref in refs:
        if ref and (ref in entries or os.path.abspath(ref) in entries or (session_key(ref) or None) in keys):
            return True
    return False


if __name__ == '__main__':
    sys.exit(0 if is_excluded(*sys.argv[1:]) else 1)
