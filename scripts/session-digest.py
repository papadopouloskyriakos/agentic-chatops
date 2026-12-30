#!/usr/bin/env python3
"""session-digest.py — daily human-in-the-loop digest for the autonomy-forward gate.

Replaces per-session SMS as the operator's review surface (2026-07-09 operator decision:
"I don't react to the SMS and I pay for it — bring HITL back to Matrix"). The session
approval SMS path (`~/gateway.autonomy_session_sms` → twilio /alert-session) is disabled;
the genuinely-critical platform dead-man SMS (watchdog / pmxcfs-wedge / canary leak, the
Alertmanager tier=1 path) stays on. This digest is the free, asynchronous, batched
replacement: one post/day the operator reads on their own cadence instead of a per-event
interrupt nobody answers.

Two sections:
  1. What the gate auto-handled since the last digest (last DIGEST_ACTIVITY_H hours) — proves
     the system is working and lists the AUTO_NOTICE actions that previously FYI-paged you.
  2. What is genuinely PARKED awaiting your decision — candidates are recent POLL_PAUSE /
     poll_unanswered sessions (DIGEST_PARKED_DAYS), then filtered against LIVE YouTrack
     resolved-state so already-auto-closed issues (the majority) drop off. Only still-open
     issues are shown, each linked, so the list is real work, not noise.

Posts to #infra-nl-prod (best-effort via the bot) and prints to stdout. Exits 0 always
(observability; never blocks). Run daily (Cronicle).

Env: GATEWAY_DB, YOUTRACK_URL, YOUTRACK_API_TOKEN(.env), MATRIX_HOMESERVER,
MATRIX_CLAUDE_TOKEN(.env), MATRIX_ROOM_INFRA, DIGEST_ACTIVITY_H (24), DIGEST_PARKED_DAYS (7).
"""
from __future__ import annotations

import datetime
import json
import os
import sqlite3
import ssl
import sys
import urllib.request

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DB = os.environ.get("GATEWAY_DB", "/home/app-user/gateway-state/gateway.db")
HS = os.environ.get("MATRIX_HOMESERVER", "https://matrix.example.net")
YT = os.environ.get("YOUTRACK_URL", "https://youtrack.example.net").rstrip("/")
# #infra-nl-prod — where the operator already watches infra traffic.
ROOM = os.environ.get("MATRIX_ROOM_INFRA", "REDACTED")
ACTIVITY_H = int(os.environ.get("DIGEST_ACTIVITY_H", "24"))
PARKED_DAYS = int(os.environ.get("DIGEST_PARKED_DAYS", "7"))
_MAX_CANDIDATES = 40  # bound the per-issue YouTrack lookups in a cron run


def _env(name: str) -> str:
    v = os.environ.get(name, "")
    if v:
        return v
    for p in (os.path.join(REPO, ".env"),):
        try:
            for line in open(p, encoding="utf-8"):
                if line.startswith(name + "="):
                    return line.split("=", 1)[1].strip().strip('"').strip("'")
        except OSError:
            pass
    return ""


def _q(db, sql, args=()):
    try:
        return db.execute(sql, args).fetchall()
    except sqlite3.Error:
        return []


def _yt_ctx():
    ctx = ssl.create_default_context()
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    return ctx


def _yt_issue(issue_id: str, tok: str):
    """Return (resolved: bool, summary: str, priority: str) or None on error."""
    try:
        url = (f"{YT}/api/issues/{issue_id}"
               "?fields=idReadable,summary,resolved,customFields(name,value(name))")
        req = urllib.request.Request(url, headers={"Authorization": f"Bearer {tok}"})
        with urllib.request.urlopen(req, timeout=8, context=_yt_ctx()) as r:
            d = json.loads(r.read())
        cf = {c["name"]: (c["value"]["name"] if isinstance(c.get("value"), dict)
                          else c.get("value")) for c in d.get("customFields", [])}
        return (bool(d.get("resolved")), d.get("summary", ""), cf.get("Priority", ""))
    except Exception:  # noqa: BLE001
        return None


def build_text() -> str:
    db = sqlite3.connect(f"file:{DB}?mode=ro", uri=True, timeout=5.0)

    # ── Section 1: activity since last digest ────────────────────────────────
    act = dict(_q(db, "SELECT COALESCE(resolution_type,'(open)'), COUNT(*) "
                      "FROM session_log WHERE started_at >= datetime('now', ?) "
                      "GROUP BY 1", (f"-{ACTIVITY_H} hours",)))
    auto = act.get("auto_resolved", 0)
    completed = act.get("completed", 0)
    # AUTO_NOTICE = the gate ACTED on a wide-blast/P0 and used to FYI-SMS you.
    notice = _q(db, "SELECT r.issue_id, COALESCE(MAX(l.issue_title), '') "
                    "FROM session_risk_audit r "
                    "LEFT JOIN session_log l ON l.issue_id = r.issue_id "
                    "WHERE r.band='AUTO_NOTICE' AND r.classified_at >= datetime('now', ?) "
                    "GROUP BY r.issue_id ORDER BY MAX(r.classified_at) DESC LIMIT 10",
                    (f"-{ACTIVITY_H} hours",))

    # ── Section 2: parked candidates (filtered live against YouTrack) ────────
    cand = _q(db, f"""
        WITH c AS (
          SELECT DISTINCT issue_id FROM session_risk_audit
            WHERE band='POLL_PAUSE' AND classified_at >= datetime('now','-{PARKED_DAYS} days')
          UNION
          SELECT DISTINCT issue_id FROM session_log
            WHERE resolution_type='poll_unanswered'
              AND started_at >= datetime('now','-{PARKED_DAYS} days')
        )
        SELECT c.issue_id, (SELECT issue_title FROM session_log s
                              WHERE s.issue_id=c.issue_id ORDER BY started_at DESC LIMIT 1)
        FROM c ORDER BY c.issue_id DESC LIMIT {_MAX_CANDIDATES}""")
    db.close()

    tok = _env("YOUTRACK_API_TOKEN")
    parked = []          # [(id, summary, priority)] genuinely still open
    unknown = 0          # candidates we couldn't confirm (YT error / no token)
    for issue_id, title in cand:
        info = _yt_issue(issue_id, tok) if tok else None
        if info is None:
            unknown += 1
            continue
        resolved, summary, priority = info
        if not resolved:
            parked.append((issue_id, summary or title or "", priority or "?"))

    # ── Render ───────────────────────────────────────────────────────────────
    lines = ["🧭 Autonomy-forward — daily HITL digest (Matrix replaces per-session SMS)"]
    lines.append(f"Last {ACTIVITY_H}h: auto-resolved {auto} · completed {completed} · "
                 f"AUTO_NOTICE {len(notice)}   |   parked awaiting you: {len(parked)}"
                 + (f" (+{unknown} unverified)" if unknown else ""))

    if notice:
        lines.append("— I acted (AUTO_NOTICE, reversible on a P0/wide-blast — FYI, no vote needed):")
        for iid, title in notice:
            lines.append(f"  • {iid} — {(title or '')[:70]}")

    if parked:
        lines.append("— PARKED, awaiting your decision (still open in YouTrack):")
        for iid, summary, prio in parked:
            lines.append(f"  • {YT}/issue/{iid} — [{prio}] {(summary or '')[:70]}")
        lines.append("Act: comment/close the YT issue, or veto in Matrix. "
                     "Reversible sessions self-timeout to the conservative default; "
                     "irreversible/critical still SMS you.")
    else:
        lines.append("✅ Nothing parked awaiting you — every recent POLL/escalation has "
                     "since resolved or auto-closed.")

    if unknown and not tok:
        lines.append("(YOUTRACK_API_TOKEN unset — parked list unverified; showing counts only.)")
    return "\n".join(lines)


def post(text: str) -> None:
    tok = _env("MATRIX_CLAUDE_TOKEN") or _env("MATRIX_ACCESS_TOKEN")
    if not tok:
        print("(no Matrix token — digest printed only, not posted)")
        return
    body = json.dumps({"msgtype": "m.text", "body": text}).encode()
    txn = f"sessdig-{int(datetime.datetime.now(datetime.timezone.utc).timestamp())}"
    req = urllib.request.Request(
        f"{HS}/_matrix/client/v3/rooms/{ROOM}/send/m.room.message/{txn}",
        data=body, method="PUT",
        headers={"Authorization": f"Bearer {tok}", "Content-Type": "application/json"})
    try:
        urllib.request.urlopen(req, timeout=8, context=_yt_ctx())
        print("(posted to #infra-nl-prod)")
    except Exception as exc:  # noqa: BLE001
        print(f"(post failed: {exc}; digest printed above)")


def main() -> int:
    text = build_text()
    print(text)
    if "--dry-run" not in sys.argv and "--print" not in sys.argv:
        post(text)
    return 0


if __name__ == "__main__":
    sys.exit(main())
