# Paging: tier-1 → ntfy phone push; SMS only for ULTRA-urgent

**Since 2026-08-25** (operator-approved plan; supersedes "tier-1 → Twilio SMS").
The operator dislikes SMS: 526 SMS/~$77 in Jul–Aug 2026, mostly Gatus flap pairs
and hourly re-pages. The phone channel is now **ntfy** (already on the operator's
Android for Element UnifiedPush); Twilio SMS survives only for the ULTRA-urgent
set + as a capped fail-over.

## Architecture

```
Prometheus NL/GR/NO ── Alertmanager  tier=1 & severity=critical ──► paging bridge (page-tier1 receiver)
Alertmanager  alertname=Watchdog  ────────────────────────────────► paging bridge /heartbeat  (repeat 2m)
paging bridge  = scripts/paging-bridge.py
    NL: nl-claude01:9106 (user unit paging-bridge.service; old alertmanager-twilio-bridge.service MASKED)
    GR: grclaude01:9106 (system unit; deployed COPY at /home/app-user/scripts/; redeploy by hand, see § Redeploying the GR bridge)
    NO: → NL bridge over the overlay (unchanged)
    ├─ every tier-1 alert → ntfy topic REDACTED (priority 5, edge-triggered: ONE push per firing
    │  episode and NEVER a timed re-page while it keeps firing (since 2026-09-23); it pages again
    │  only after it resolved and re-fires, and not within PAGING_REPAGE_S=6h of the last page;
    │  resolved → one SILENT push, priority PAGING_RESOLVED_PRIORITY=2)
    ├─ every tier-2 alert → ntfy topic alrt-quiet (NTFY_TOPIC_TIER2; priority PAGING_TIER2_PRIORITY=2:
    │  visible, never rings, never SMS, no SMS fail-over) — for standing conditions such as a dead
    │  reclaimer; subscribe on the phone with the per-topic sound OFF. Same episode rules as tier 1.
    ├─ labels.page == "sms" → Twilio SMS too  ◄── THE ULTRA ALLOWLIST, declared on the PrometheusRule
    ├─ ntfy publish fails → SMS fail-over (cap PAGING_SMS_FAILOVER_CAP_PER_H=3, then 1 notice/h)
    ├─ ntfy /v1/health fails ×3 → one "PagingPushDown" SMS (edge-triggered) + paging_ntfy_up=0
    ├─ Watchdog silent >15 min → "PrometheusHeartbeatLost site=X": ntfy always; SMS only when
    │  site == PAGING_SITE (NL pages nl, GR pages gr; site=no is ntfy-only — an overlay flap must
    │  not double-page beside the partition SMS)
    └─ metrics → /var/lib/node_exporter/textfile_collector/paging_bridge.prom (NL scraped; GR not yet)
Gatus (NL) ── native ntfy provider → REDACTED (Twilio provider REMOVED)
freedom-qos-toggle.sh: Freedom DOWN → SMS+push (ULTRA) · RECOVERED → push only
budget-pppoe-health.sh: dual-WAN fail → SMS+push (ULTRA) · recovery → push only
gr-inalan-wan-monitor.py (grsyslogng01, LTE): isolation → SMS+push (ULTRA) ·
    re-notify → push hourly, SMS ≤ every GR_WAN_SMS_RENOTIFY_S=6h · restored → push only
gr-watches-nl.py (grclaude01, timer 1/min): NL degraded 5 min → NLSiteDegraded via the GR
    bridge (push; SMS only via fail-over) · re-notify hourly · recovery → one push
    (docs/runbooks/gr-watches-nl.md, IFRNLLEI01PRD-2992)
```

## Why once-per-episode (2026-09-23)

Between 21 Sep 23:07 and 23 Sep 20:36 NL the NL bridge sent **61 pushes** (41 firing + 20
resolved) for seven storage alerts that were all one fault: a read-only filesystem on
`seaweedfs-volume-0` (IFRNLLEI01PRD-2850). Four of the seven were standing "reclaimer dead-man"
conditions that the old `REPAGE_S` logic re-paged every 6 h (16 pushes/day by design), every
resolve rang, and the flapping trio added a page+resolve pair per window. The operator disabled
the app. Now: a page per episode, silent resolves, a quiet topic for standing conditions
(`tier = "2"` on the PrometheusRule), and Alertmanager inhibition so one storage incident
produces one page (infra `namespaces/monitoring/main.tf`).

## The ULTRA-urgent set (operator decision 2026-08-25)

SMS + ntfy: **site partition/isolation** (`IntersiteBGPPartition` [`page="sms"`],
GR-isolated monitor, NL dual-WAN fail) · **paging path dead** (PagingPushDown,
PrometheusHeartbeatLost own-site) · **hypervisor** (`PVEPmxcfsWedged`,
`PVEMemoryPressureCritical` [both `page="sms"`]) · **Freedom ISP DOWN**.
Everything else tier-1 (the 8 edge-security alerts, plus `TerritoryGrounderDown` —
outside-in probe of TG's console `/api/healthz`, 5m, operator decision 2026-09-18 "ntfy",
TG-565; NL `estate-alerts.tf` group `territory-grounder`) = ntfy only. The 26 alerts
SMS-disabled on 2026-08-01 stay **Matrix/YouTrack-only** (operator: do not restore).

## ntfy server

Matrix stack on nl-matrix01 (`docker/nl-matrix01/matrix/` in NL infra repo,
infra MR !518). **Real auth since 2026-08-25**: `auth-file /var/lib/ntfy/user.db`
(host `/srv/matrix/ntfy-data/`), `deny-all` + ACLs: `everyone up* rw` (UnifiedPush),
`alerts-pub alrt-* write-only` (token in gateway `.env` `NTFY_TOKEN`), `kyriakos
alrt-* read-only` + `up* rw`. Publish URLs: NL LAN `http://10.0.X.X:8880`,
GR/phone public `https://matrix.example.net` (root `alrt-*` nginx route).
⛔ **Never change `NTFY_BASE_URL`** — live Synapse pushers hold absolute root `up…`
pushkeys. Operator credentials: REDACTED on
nl-claude01 (user `kyriakos` + password + token).
Gatus reads the token via `TF_VAR_gatus_ntfy_*` (Atlantis `/srv/atlantis/ntfy.env`) and the drift CI
fetches OpenBao `secret/ci/gatus-ntfy` (seeded 2026-08-25 with the node root token — see memory
`reference_openbao_admin_access`; drift pipeline #50661 verified clean).

**Phone setup (operator, one-time):** ntfy app → Settings → Manage users → add
user `kyriakos` for `https://matrix.example.net` (password from the cred
file) → Subscribe to topic `REDACTED` → enable instant delivery + a loud
per-topic sound. Test: `bash -c 'set -a; . .env; set +a; curl -H "Authorization: Bearer $NTFY_TOKEN" -d test "$NTFY_URL/REDACTED?title=test&priority=3"'`

## Phone app — what the first onboarding taught us (2026-08-26)

- **nginx routes the app needs on the public hostname** (`matrix.example.net`, infra !518/!520/!522): `/_matrix/push/v1/notify`, `/ntfy/` (prefix-stripped), **`/v1/`** (the app validates a user against `/v1/account` — without this route it says "login failed" even with a correct password), and **one topic-list route** `^/((up…|alrt-…)(,(up…|alrt-…))*)(/.*)?$` — the app multiplexes ALL topics of a server over one WebSocket at `/topicA,topicB/ws`; single-topic routes 404 it into element-web → "connection error: websocket not supported", and that also kills UnifiedPush (Element push) on the same connection.
- **401 on `/REDACTED/auth` with the right username = a stale stored user entry on the phone.** Manage users → delete the entry → subscribe again → enter the credential fresh. The password is deliberately the operator's chosen one; never rotate it unasked ([[feedback_hand_over_requested_secrets_dont_rotate_unasked]]).
- **Diagnose from the server, not the phone:** nginx access log (`/srv/matrix/nginx-logs/access.log`, UA `ntfy/1.x`) shows path + status + the Basic-auth username; ntfy's manager stat `subscribers=N` (`docker logs ntfy`) is the truth for live streaming subscriptions (⚠ 2026-09-21, IFRNLLEI01PRD-2885: with the host's syslog log driver `docker logs` reads Docker's local cache, which was found corrupt, `log message is too large`; recreate the ntfy container to fix, and as a log-free check poll `GET /REDACTED/json?poll=1&since=15m` with the operator credential) — a long-lived JSON stream is only logged by nginx when it closes. After repeated WS failures the app may switch to ntfy's JSON-stream protocol; that is still real-time.
- **Test WebSocket upgrades with `curl --http1.1`** (HTTP/2 has no Upgrade semantics → false 400).
- **Click action:** every page carries a `Click` URL → Grafana alerting list filtered on the alertname (`PAGING_CLICK_URL?search=…`). Alertmanager's `generatorURL` is the in-cluster Prometheus (`monitoring-kube-prometheus-prometheus.monitoring:9090`, dead from a phone) — `PAGING_USE_GENERATOR_URL=1` re-enables it only if Prometheus ever gets a public `externalUrl`.
- **A bridge that publishes via the public route must probe `NTFY_HEALTH_URL=https://matrix.example.net/ntfy/v1/health`** (root `/v1/health` is element-web) — the GR bridge false-fired one PagingPushDown SMS before this was set.

## Config (gateway `.env`, env-overridable)

`NTFY_URL` · `NTFY_TOPIC_TIER1=REDACTED` · `NTFY_TOKEN` · `PAGING_SITE=nl|gr` ·
`PAGING_SMS_FAILOVER=1` · `PAGING_SMS_FAILOVER_CAP_PER_H=3` · `PAGING_REPAGE_S=21600` (min gap between two pages of one alert; no timed re-page) · `NTFY_TOPIC_TIER2=alrt-quiet` · `PAGING_TIER2_PRIORITY=2` · `PAGING_RESOLVED_PRIORITY=2` ·
`PAGING_NTFY_PROBE_S=60` · `PAGING_NTFY_DOWN_AFTER=3` · `PAGING_WATCHDOG_TIMEOUT_S=900` ·
`PAGING_TEXTFILE` · `PAGING_DRY_RUN=0` · `PAGING_SMS_LABEL=page` / `_VALUE=sms` · `NTFY_HEALTH_URL` (public-route bridges) · `PAGING_CLICK_URL` / `PAGING_USE_GENERATOR_URL=0`.
GR bridge env lives in `/home/app-user/.config/am-twilio/env` on grclaude01
(`AM_TWILIO_ENV` — name kept for compatibility). ⚠ A bridge publishing via the PUBLIC
route must set `NTFY_HEALTH_URL=https://matrix.example.net/ntfy/v1/health` —
the root `/v1/health` is element-web, not ntfy (caught live 2026-08-26: one false
PagingPushDown SMS from the GR bridge).

## Redeploying the GR bridge (after every bridge change)

The bridge on grclaude01 is a hand-copied script: no checkout, no sync job. After any
merged change to `scripts/paging-bridge.py` or `scripts/lib/ntfy.py`:

```bash
H=app-user@10.0.X.X
ssh -i ~/.ssh/one_key $H 'cp -p ~/scripts/paging-bridge.py ~/scripts/paging-bridge.py.bak-$(date +%Y%m%d)'
scp -i ~/.ssh/one_key scripts/paging-bridge.py $H:scripts/paging-bridge.py.new
scp -i ~/.ssh/one_key scripts/lib/ntfy.py $H:scripts/lib/ntfy.py
ssh -i ~/.ssh/one_key $H 'cd ~/scripts && python3 -m py_compile paging-bridge.py.new \
  && mv paging-bridge.py.new paging-bridge.py && sudo systemctl restart paging-bridge \
  && sha256sum paging-bridge.py lib/ntfy.py'   # must equal the repo checksums
```

Episode state is in memory only, so a restart while a GR tier-1 alert is firing sends one new
push for it. A resolve for an alert the new process never paged is skipped.

**Why this section exists (22 Dec 2026):** the GR copy was still the 25 Aug 2026 version, without
the once-per-episode change of 23 Sep 2026. `[gr] TemporaryOverrideExpired` (the parked GR Thanos
compactor, end date 20 Dec 2026) therefore pushed to the phone every 6 hours from 21 Dec 2026.
Fixed by redeploying the script and renewing the date to 31 Mar 2027 (GR infra !200). The alert
fires again from 1 Apr 2027 unless the parking is re-decided (IFRGRSKG01PRD-313).

## Kill switches / maintenance

- `PAGING_SMS_FAILOVER=0` in `.env` + restart → no SMS fail-over (ULTRA `page=sms` still SMSes).
- `PAGING_DRY_RUN=1` + restart → both channels log-only (Alertmanager upgrades, Watchdog tests).
- `XDG_RUNTIME_DIR=/run/user/1000 systemctl --user stop paging-bridge` → no pages at all;
  Matrix/YT triage (`webhook-n8n` sibling route) is untouched.
- Revoke the publish token: `docker exec -e NTFY_AUTH_FILE=/var/lib/ntfy/user.db ntfy ntfy token list` → `token remove alerts-pub tk_…` on nl-matrix01.
- ⛔ Do NOT unmask/re-enable `alertmanager-twilio-bridge.service` — masked on purpose
  (SMS-only legacy path; a "fix-it" session must not resurrect it).

## Self-monitoring

`PagingBridgeStale` + `PagingPushDown` (critical, deliberately **no tier** — a dead
bridge can't page through itself; they reach Matrix/YT). The bridge SMSes
PagingPushDown internally the moment its probe fails 3×. Registry:
`prom:paging_bridge` (critical). **Known limitation:** the NL unit runs in the user
slice at `oom_score_adj=200` (OOM-killed 4× on 2026-08-25) — a root-installed system
unit with `OOMScoreAdjust=-500` would harden it (operator decision pending). GR
bridge metrics are written but **unscraped** (no Prometheus scrapes
grclaude01:9100) — the new alerts are NL-scoped; adding the GR scrape is a
follow-up.

## Rollback

Bridge: `systemctl --user unmask alertmanager-twilio-bridge && systemctl --user disable --now paging-bridge && systemctl --user enable --now alertmanager-twilio-bridge`
(old script returns via `git checkout <pre-cutover> -- scripts/alertmanager-twilio-bridge.py`).
ntfy/nginx: revert infra MR !518 files + `docker restart ntfy` / `nginx -s reload`.
Gatus / labels / Alertmanager: revert the infra MRs via Atlantis.

## Deliberately out of scope

Restoring the 26 SMS-disabled alerts · quiet topic for non-tier-1 criticals ·
off-estate dead-man for the bridge itself · cross-site Watchdog · NO local bridge ·
iOS (`upstream-base-url` unset) · `ntfy.example.net` hostname · deleting the
retired `/alert-session` code · Gatus alerting for GR/NO · MeshSat SOS SMS (product).
Historical docs/memories keep the name `alertmanager-twilio-bridge.py` deliberately.
