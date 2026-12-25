# claude-gateway vs. Microsoft Agent Governance Toolkit (AGT) — Benchmark

> **STATUS: BENCHMARKED — IMPLEMENTATION POSTPONED (awaiting operator orders).**
> Ran 2026-07-01 at operator request. No code/config changed. Findings below are recorded
> for future traceability: we assessed the gap, decided **not** to implement, and are holding
> until further orders. When implementation is authorized, this doc is the baseline; the
> "Decision log" section at the bottom must be appended to (never rewritten).

**Audited:** `github.com/microsoft/agent-governance-toolkit` @ `9a1d191`, VERSION **5.0.0** (Public Preview) — 4,866 files, 5 language SDKs (Python full-stack + TS/.NET/Rust/Go core), 10 RFC-2119 specs / **992 conformance tests**, 29 ADRs.
**Against:** claude-gateway agentic orchestrator (n8n + `claude -p` infra ChatOps), live @ branch `fix/lab-stats-pve01-wedge-amplifier`.
**Method:** cloned + full read of README, all 10 specs, 20 compliance docs, ARCHITECTURE, LIMITATIONS; two adversarial extraction agents; scored our deployed controls (verified against live repo files, not CLAUDE.md claims).

---

## 0. Framing — these are two different species

AGT is a **horizontal governance SDK**: an embeddable control *library* + formal spec suite that any agent framework drops in to enforce governance **at the tool-call boundary, in-process, deterministically, before the model's intent reaches the wire**. It ships nothing operational — no live infra, no incidents, no deployed alerting. Its deliverable is the *control catalog* and the conformance tests that prove a control behaves. It is honest that it governs *action attempts, not outcomes* (LIMITATIONS §2) and is not a sandbox/model-safety/turnkey-compliance product.

claude-gateway is a **vertical production system**: one deployed orchestrator doing real infrastructure remediation across two sites, single-tenant, single trusted operator, with governance controls specialized to that mission (autonomy-forward gating, self-healing platform controller, deployed Prometheus/Twilio alerting, 800+ real session corpus, self-monitoring bricks).

This is not "who wins." AGT is the **reference specification of what a complete control surface looks like** for governing *arbitrary untrusted agents you don't control*. We measure how much of that surface our production system implements — and, symmetrically, where our *operational* maturity exceeds what AGT's library even attempts. **Critical caveat (see §5):** roughly half of AGT's A-grade controls solve a multi-tenant / untrusted-agent threat model that claude-gateway (single-tenant, one trusted operator) does not have.

---

## 1. Scorecard against AGT's 8 control dimensions

| # | AGT dimension | AGT (spec/library) | claude-gateway (deployed) | Our grade |
|---|---------------|--------------------|---------------------------|-----------|
| 1 | **Policy enforcement** | Declarative YAML/OPA/Cedar, 9 operators, 4 conflict-resolution strategies, folder-merge **deny-immutability**, per-**tool-call** interception <0.1ms, fail-closed | Regex risk classifier (`classify-session-risk.py`) → **reversibility-keyed bands** (AUTO/AUTO_NOTICE/POLL_PAUSE); fail-CLOSED prediction gate (infragraph); `RISK_FAIL_CLOSED=1`. Gates the **session envelope**, not each tool call | **C+** |
| 2 | **Identity & trust** | Per-agent **DID + Ed25519**, sponsor binding, 15-min credentials, trust 0–1000 (5-dim EMA + decay + contagion), 5-invariant delegation hash-chains, SPIFFE SVID, IATP handshake | **One shared `app-user` SSH cred** across all agents; static long-lived `.env` tokens; OpenBao dormant; no agent trust scoring; `StrictHostKeyChecking=no` | **D** |
| 3 | **Execution sandbox / rings** | 4 privilege rings (Ring 0 SRE-witness-gated), per-ring resource+rate limits, trust-gated elevation, kill switch (6 reasons + handoff→compensation), quarantine | `--dangerously-skip-permissions`; no rings/sandbox; claimed `MemoryMax` absent. **But:** kill-switch sentinels + `session-tripwire.sh` + watchdog; actuator heal-cap (3/hr→CrashLoopBackOff→SMS); sub-agents least-agency-by-construction (all exclude Edit/Write) | **C** |
| 4 | **SRE / reliability** | SLO enum + 8 SLIs + error-budget/burn-rate engine, circuit breakers (**half-open manual in preview**), 12 chaos fault-types, 6 alert channels, golden-trace replay | **STRENGTH.** Textbook CB with **real auto half-open** (`circuit_breaker.py`), Prom-exported + alerted; deployed chaos (MTBF/availability); dead-man heartbeat + synthetic canary; incident lifecycle in YouTrack. Weaker: no formal error-budget SLI engine, 2 alert channels, open replay loop | **B+** |
| 5 | **Audit & tamper-evidence** | Linear hash-chain **+ Merkle tree + inclusion proofs**, **Decision BOM** (4-phase, completeness score, per-decision model provenance), 12 event kinds, retention policy | **SHA-256 hash-chained** `session_risk_audit` (`verify-governance-chain.py` + `GovernanceChainBroken` tier-1) — **newly closed the linear-chain gap**; 17 typed event types; indefinite retention (> Art.12 6-mo); EU AI Act GOV-EUAIA-001. Gaps: no Merkle/proofs, no Decision-BOM provenance (model-at-decision-time lives in a separate store), chain covers only the risk table | **B−** |
| 6 | **MCP security gateway** | 6 threat types, tool fingerprint + **rug-pull** (hash-diff→CRITICAL), **Levenshtein typosquat**, hidden-Unicode/encoded-payload scan, 8-type schema drift, HMAC signing, OSV CVE feed | **Consumer of a fixed, operator-curated MCP set** (netbox/proxmox/k8s/youtrack/n8n…); **no supply-chain vetting as a gated control** (ASI04 unevidenced). Lower surface (not a multi-tenant MCP host), but no fingerprint/rug-pull/typosquat detection | **D** |
| 7 | **Shadow-AI discovery / inventory** | agent-discovery finds unregistered agents (processes/configs/repos); marketplace plugin signing + trust | **STRENGTH.** Component Registry (320 components, `RegistryCriticalDark` tier1, self-registering) + Interaction Graph (multi-writer conflict detection) mechanizes the dark-component class. No cryptographic plugin trust | **B** |
| 8 | **Standards-compliance coverage** | Doc suite: OWASP ASI 10/10, NIST RMF (19 subcats), EU AI Act, SOC2, ISO-42001, CIS, post-market monitoring, retention — *self-assessments* (AGT's own SOC2 = 0/5 full, EU AI Act = 0/11 full) | `audit-owasp-agentic.py` (deployed read-only ASI posture audit), EU AI Act mapping, NIST 5-signal drift telemetry, 39-fixture jailbreak corpus (incl. Greek). Fewer formal mapping docs; ASI not adversarially red-teamed | **C+** |

**Composite:** ~**B−** against AGT's full control catalog — a *deep vertical subset*: A-grade on the operational/verification/meta-monitoring axes AGT under-specifies, C/D on the identity, per-call-interception, sandbox, and MCP-supply-chain axes AGT specifies in depth.

---

## 2. Where we EXCEED AGT's design (operational maturity AGT's library lacks)

1. **Outcome verification, not just attempt logging.** AGT explicitly logs *decisions/attempts, not whether the action succeeded* (LIMITATIONS §2). We run **independent mechanical outcome verification** — the infragraph `match/partial/deviation` verdict the acting LLM has **no write path to**; auto-resolve fails CLOSED on anything not verified `match`. Kills the MAST "agent grades itself" class AGT does not address.
2. **Reversibility-keyed autonomy bands** — a finer HITL model than AGT's binary `require_human_approval`; three bands driven by an irreversibility pattern-bank + fail-closed prediction gate + P0-host awareness.
3. **Circuit-breaker maturity.** Our breaker auto-enters HALF_OPEN with a canary; **AGT's SRE spec ships HALF_OPEN wired-but-never-auto-entered in Public Preview** (recovery is manual `force_close()`).
4. **Deployed meta-monitoring ("who watches the watchdog").** Dead-man heartbeat with an `absent()` clause + tier-1 SMS while its own Matrix alerts are muted; synthetic-incident canary on an isolated DB. AGT has no equivalent monitor-death control.
5. **Everything is live.** 800+ real sessions, Prometheus rules deployed as in-cluster IaC, Twilio SMS on tier-1, a self-healing k8s-style platform controller. AGT is a library + conformance tests; it actuates nothing.

## 3. Where AGT decisively exceeds us (real gaps, ranked)

1. **Per-agent cryptographic identity (biggest gap).** DID + Ed25519 + SPIFFE + 15-min scoped credentials vs. our **one shared SSH cred** → a borrowed-credential lateral compromise is uncontained.
2. **Per-tool-call interception.** AGT gates *every* tool call in deterministic code before execution; we gate the session's *proposed plan* + *final band*, and the dispatched session runs `--dangerously-skip-permissions`.
3. **Privilege rings + sandbox + per-ring resource/rate limits.** We have kill/quarantine *semantics* but no OS-level ring model or per-tool resource caps.
4. **Declarative policy language** with conflict-resolution + folder-merge deny-immutability + OPA/Cedar. Ours is hardcoded regex, not a governable artifact.
5. **Merkle tree + inclusion proofs + Decision BOM** (per-decision model/version provenance). We have a linear hash-chain on one table only.
6. **MCP supply-chain scanning** (rug-pull/typosquat/poisoning/hidden-instruction/schema-drift). We have none.
7. **Delegation-chain cryptographic invariants** (monotonic narrowing, hash-linkage, Sybil-resistant trust ceiling).
8. **Formal framework-mapping doc suite** (ISO-42001, SOC2, CIS, post-market monitoring, record-retention) + 992 conformance tests + RFC-2119 specs.

## 4. Honest note on AGT's own claims

AGT's README is **more affirmative than its own docs**: badges assert "SOC 2 control mapping" and "AARM R1–R9 satisfied," but `soc2-mapping.md` is **0/5 fully covered**, `eu-ai-act-checklist.md` is **0/11 fully covered** (Art. 6/9/26 "functionally non-compliant"), and **AARM R1–R9 is never defined in-repo** (asserted via badge + external link only). It is a Public-Preview reference architecture with acknowledged unimplemented gaps (quarantine runtime enforcement, external commitment anchoring = no-op, additive audit fields outside the canonical hash, DID prefix inconsistency across SDKs). Read it as the *target spec*, not a certified control plane.

## 5. Strategic assessment — why we did NOT rush to close all 8

Grinding all 8 dimensions to A is **conformance work against a rubric written for a different threat model.** AGT governs *arbitrary untrusted agents you don't control* (multi-tenant hosts) — hence per-agent DIDs, privilege rings, MCP rug-pull scanning, Sybil-resistant delegation chains. claude-gateway is **single-tenant, one trusted operator, own hardware**. Roughly half of AGT's A-grade controls defend against a lateral-movement / untrusted-plugin threat that is a rounding error in our deployment.

The genuinely valuable subset for *our* threat model — an agent acting **unattended for months** — is **blast-radius containment** (a runaway needs a cap) and controls we already lead on (outcome-truth the LLM can't fool; reversibility-keyed autonomy; monitor-death detection). Only **2 of the 8** gaps (Identity #3.1, Sandbox #3.3) serve that; the other 6 are largely cosmetic-for-us. **Decision: record the full gap, prioritize by our real threat model (not AGT's), and hold implementation until ordered.**

## 6. Prioritized adoptions (WHEN authorized — not started)

**Critical path (serves unattended-autonomy safety):**
1. **Per-agent identity + scoped short-lived credentials** — retire the shared SSH cred; wake the dormant OpenBao path. Effort: **L**. Closes #3.1 + AGT ASI03/ASI07.
2. **Real process confinement** — firejail/nsjail around `claude -p` + enforced `MemoryMax` + egress allowlist. Effort: **L**. Closes #3.3.

**Cheap additive wins (do opportunistically):**
3. **MCP fingerprint + drift monitor** — hash-pin each MCP tool's description+schema, alert on rug-pull/drift. Effort: **S**. Closes ASI04.
4. **Decision-BOM enrichment** — stamp `model+version+plan_hash` *into* the already hash-chained decision row. Effort: **M**.
5. **Extend the hash-chain to the platform-controller append-text log** (currently unchained). Effort: **S**.
6. **Lift the regex risk-bank into a lint-able `policy.yaml`** (deny-immutable) so gating is a reviewable governed file. Effort: **M**.

**Deferred as low-value-for-us:** Merkle/inclusion-proofs, delegation-chain Sybil resistance, agent trust-scoring 0–1000, marketplace plugin signing, full ISO-42001/SOC2/CIS mapping docs — these serve a multi-tenant/untrusted-agent posture we don't have.

---

## Decision log (append-only — never rewrite)

- **2026-07-01** — Benchmark run at operator request (this document). Outcome: **gap recorded, implementation POSTPONED pending further orders.** No code or config changed. Owner: operator. Next action: none until authorized; when authorized, start the §6 critical path (Identity, Sandbox).
