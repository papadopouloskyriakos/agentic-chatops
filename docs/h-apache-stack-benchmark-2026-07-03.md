# claude-gateway vs. h-apache-stack-dev — Benchmark

**Date:** 2026-07-03
**Subject:** `github.com/h-network/h-apache-stack-dev` (cloned to `/tmp/h-apache-stack-dev`, 142 files, HEAD `2309571`)
**Method:** 32-agent adversarial audit workflow (`wf_ed67da81-742`) — 6 subsystem deep-readers → dual ASA-conformance maps → 11-dimension head-to-head each independently verified → overclaim + completeness critics. Every grade was checked by a second agent; one grading contradiction was caught and corrected (see §3, Orchestration).
**Reference standards:** claude-gateway's own 11-dimension orchestrator-plane rubric (`docs/orchestrator-plane-benchmark-2026-06-26.md`) + the Asimov Safety Architecture IETF draft (`draft-baysal-asimov-safety-architecture-00`).
**Status:** Analysis only. No code changed in either repository.

---

## 0. Framing — two different species

These systems are not competitors; they are complementary layers scored on a shared rubric.

- **h-apache-stack-dev** is a clean, single-VM **reference platform**: it runs `claude -p` as a killable Temporal workflow and re-judges **every Bash command the agent issues** through a dual-gate (deterministic floor + stateless LLM judge) before dispatching it over a gRPC bridge to an **isolated remote executor**. Narrow scope, deep rigor, 988 end-to-end runs / 0 failures. It brands itself the "reference implementation of the Asimov Safety Architecture."
- **claude-gateway** is a sprawling **production fleet-governance system**: it governs a real two-site homelab (NetBox 310 devices, ~320 registered agentic components) via n8n-orchestrated Claude-Code sessions, with deep observability, evaluation, reversibility-keyed autonomy, and a tamper-evident audit chain — but bespoke, uneven security-identity, and its safety gate largely fires at **plan time, off the dispatched path**.

The single most important thing the rubric structurally *cannot* see: **enforcement altitude.** h-apache gates *per-command, synchronously, pre-execution*; claude-gateway gates *once per session/plan*. Each is strong exactly where the other is blind. Read the scorecard with that in mind.

---

## 1. Composite scorecard (11 dimensions)

| # | Dimension | h-apache | claude-gateway | Winner |
|---|-----------|:--------:|:--------------:|--------|
| 1 | Liveness & Self-Healing | C+ | **A−** | claude-gateway |
| 2 | Separation of Concerns (Control vs Mission) | B+ | **A−** | claude-gateway |
| 3 | Orchestration & Coordination Topology | B− | **B** | claude-gateway *(corrected)* |
| 4 | Durability, State & Recovery | **A−** | B | **h-apache** |
| 5 | Failure Handling & Resilience | B+ | **A−** | claude-gateway |
| 6 | Supervision, Termination & Verification | **A−** | B+ | **h-apache** |
| 7 | Human-in-the-Loop & Reversibility Guardrails | B− | **A−** | claude-gateway |
| 8 | Observability & Distributed Tracing | C | **B+** | claude-gateway |
| 9 | Evaluation & Benchmarking | B− | **A−** | claude-gateway |
| 10 | Governance, Auditability & Traceability | C− | **A−** | claude-gateway |
| 11 | Security & Least-Agency (Identity/Sandbox/Signing) | **B−** | C+ | **h-apache** |

**Composite GPA:** claude-gateway **≈ B+ (3.37)** · h-apache-stack **≈ B− (2.80)**.
**Tally:** claude-gateway wins **8**, h-apache wins **3**.

h-apache's three wins are its identity: it wins on **depth** where it has invested — durable execution, kill-the-actor supervision, and per-command least-agency. claude-gateway wins on **operational breadth and maturity** — everything a system needs to run a real fleet unattended for months.

---

## 2. ASA conformance — both systems vs. the 8 hard criteria

The ASA draft (§20) is all-or-nothing: an implementation conforms only if it meets **all eight**. h-apache claims to be the reference implementation, so it is held to the letter. claude-gateway makes **no** ASA claim — its column is a neutral measurement.

| # | ASA hard criterion | h-apache | claude-gateway |
|---|--------------------|:--------:|:--------------:|
| 1 | Dual-gate pipeline (deterministic + stateless judge, in sequence) | **MEETS** | PARTIAL |
| 2 | Gate-2 statelessness (zero conversation context) | **MEETS** | PARTIAL |
| 3 | Four-layer priority hierarchy (Base>Security>Operational>Behavioral) | FAILS | FAILS |
| 4 | Fail-closed on any gate error | **MEETS** | **MEETS** |
| 5 | Architectural separation (reasoning ≠ judge model instance) | **MEETS** | **MEETS** |
| 6 | Audit record completeness + model-inaccessible storage | FAILS | PARTIAL |
| 7 | Inter-component signing (HMAC or equivalent) | FAILS | FAILS |
| 8 | Least privilege (non-root, capability-restricted) | FAILS | PARTIAL |
| | **Conforms?** | **No — 4/8** | **No — 2/8 + 4 partial** |

**h-apache verdict:** meets 4 of 8. It genuinely nails the pieces it emphasises — statelessness (judge sees only policy + one command, temp 0, history folded into the *reasoner* never the judge), fail-closed, kill-the-actor, and model-inaccessible audit *storage*. But four criteria are unmet, three structurally:
- **#3 four-layer hierarchy** — arguably the conceptual core of ASA — **is entirely un-encoded.** The gate is exactly two mechanisms (a fixed 4-regex floor + one LLM judge over an opaque freeform NL policy). There is no L1/L2/L3/L4 priority hierarchy anywhere in the repo.
- **#7 HMAC signing** does not exist. The tool-call/verdict report is an **unauthenticated JSON POST** to `camel:8080/api/agents/tool-calls`, and `RecordToolCallProcessor` signals *any* named workflow with no verification. Anyone with network reach can **forge or whitewash audit records** (`verdict=ALLOW, exitCode=0`) into any agent's history. The store is append-only but the *ingest path* is spoofable — so "tamper-isolated audit trail" (README) is only half true.
- **#8 least privilege** — the highest-value target violates it: `ramp-off` (the executor that runs arbitrary `bash -lc`) and `rampd` (the bridge) have **no `USER` directive and run as root**, with no `cap_drop`/`no-new-privileges`/`read_only` in any compose file. Non-root is set only on camel/worker/agent.
- **#6 audit record** is missing the ASA-required **user ID**, a per-action **action ID**, and any **separation of Gate-1 vs Gate-2 results** (both collapse into one `verdict` field).

**claude-gateway verdict:** 2 full + 4 partial + 2 fail — expected and honest for a single-tenant, one-trusted-operator threat model. Where it aligns it is genuine, and in two places it **exceeds** ASA: a **SHA-256 hash-chained tamper-evident audit** (ASA only makes signing optional) and a **reversibility-keyed 3-band gate** finer than ASA's implicit binary, plus a **mechanical (non-LLM) outcome verdict** that over-satisfies verification. Its gaps are deliberate: it gates at the session envelope with `bypassPermissions` dispatch rather than per-action; flat deny-wins precedence instead of a 4-layer hierarchy; shared SSH cred, no sandbox/egress; no HMAC bus; and an audit store co-resident with (and writable by) the reasoning model — **detection, not prevention.**

**Meta-honesty note:** `draft-baysal-asimov-safety-architecture-00` is an **informational individual Internet-Draft authored by the same person who wrote h-apache-stack** (Halil Ibrahim Baysal / h-network) — not IETF-endorsed or working-group output. The repo brands itself the reference implementation of a spec **its own author drafted**, and then conforms to half of it. That is legitimate publishing, but the "IETF Internet-Draft / formally specified" framing borrows a standards-body pedigree the document does not carry. A benchmark reader should treat the badge as a **design manifesto, not third-party validation.**

---

## 3. Per-dimension head-to-head

**1. Liveness & Self-Healing — claude-gateway (A− vs C+).** claude-gateway owns component liveness *as a set*: a dead-man watchdog → SMS, a synthetic-incident canary, and the Plane-A platform-controller (a k8s-style reconcile actuator with per-target heal caps → CrashLoopBackOff → escalation). h-apache has Docker `restart` policies and Temporal retries but nothing that owns liveness across components or heals proactively.

**2. Separation of Concerns — claude-gateway (A− vs B+).** Both cleanly separate the safety judge from the reasoning model (ASA #5). h-apache separates ingress/orchestration/transport/execution into disciplined modules. claude-gateway goes further at the governance altitude: an explicit **control-plane vs mission-plane** split (platform-controller keeps the *platform* alive but is forbidden from touching the *mission* — no VM-resize/reboot/incident-resolve).

**3. Orchestration & Coordination Topology — claude-gateway (B vs B−), corrected.** *The original grader assigned claude-gateway B and h-apache B−, then declared h-apache the winner by silently re-scoping the dimension to "Durable Execution Rigor" (h's one strength). The verifier flagged this: you cannot award a head-to-head to the lower-graded system.* On the dimension **as written** (durable engine + task queue + sub-agents + handoffs), h-apache scores **zero on two of four** — no sub-agents, no handoffs, one activity per workflow — while claude-gateway is live-exercised on three of four (multi-step choreography across 818 sessions, a 180-job Cronicle queue with per-job history, durable pause/resume). claude-gateway's differentiating multi-agent/handoff tier is **built-but-dormant** (0 Task invocations, `handoff_log=0`), which correctly caps it at B — but its edge rests on the *live* elements, not the dormant tier. **Re-scoped as "Durable Execution Rigor," h-apache wins clearly** (true event-sourced replay vs n8n checkpointing); on the bundled dimension, the edge is claude-gateway's.

**4. Durability, State & Recovery — h-apache (A− vs B).** h-apache's strongest dimension. Temporal is genuine **effectively-once, event-sourced durable execution**: replay from history, deterministic signal folding, typed non-retryable failures, `RetryOptions.maximumAttempts(3)`, a 10s-heartbeat→cancel→SIGKILL cascade — load-proven at 500 agent runs / 0 fail. claude-gateway's durability is n8n + `nohup` + PID-poll + JSONL with SQLite pause/resume (`claude -r`) — real, but checkpoint-school, less crash-consistent, and its recovery loop (`rollback_to()`/`latest()`) is only exercised by the e2e test.

**5. Failure Handling & Resilience — claude-gateway (A− vs B+).** Both fail closed on their gate paths. h-apache has clean typed `ApplicationFailure`s and graceful degradation under load. claude-gateway adds **auto-half-open circuit breakers** (4 named RAG breakers with Prometheus alerting), fail-closed *prediction* gating, and a documented history of hardening real outages — a broader resilience surface. (Caveat: h-apache has a narrow fail-**open** path — `set -u` only, no `pipefail`; if `jq` fails to extract the command the hook exits 0 = ALLOW, ungated.)

**6. Supervision, Termination & Verification — h-apache (A− vs B+).** h-apache **kills the actor, not just the action**: a KILL verdict walks the PPID chain, SIGKILLs `claude`, and forces the workflow to non-retryable `AgentKilled`/FAILED with `gateOutcome=KILLED`; cancelling the workflow kills the whole process *tree* including the in-flight remote command — verified, not assumed. claude-gateway has excellent **outcome verification** the LLM cannot forge (mechanical match/partial/deviation verdicts) but weaker actor-termination (a session tripwire, not a guaranteed process-tree kill). (Caveat: h-apache's `gateOutcome` has a **3s delivery race** — a real KILL can silently resolve CLEAN if a trailing signal misses the window.)

**7. HITL & Reversibility-Keyed Guardrails — claude-gateway (A− vs B−).** claude-gateway's reversibility-keyed 3-band autonomy gate (AUTO / AUTO_NOTICE+SMS / POLL_PAUSE+SMS) keyed on a fail-closed prediction is materially more sophisticated than h-apache's per-request policy binding. h-apache's strength here is that **the policy travels with each request** and is recorded next to the verdict — elegant, but binary allow/deny with no reversibility awareness or human-escalation ladder.

**8. Observability & Distributed Tracing — claude-gateway (B+ vs C).** claude-gateway: 1530 Prometheus series / 63 writers / 35 agentic alerts, OpenObserve OTLP traces, Langfuse LLM traces, a 31-panel control-plane dashboard. h-apache: a clean OTLP→Telegraf→TimescaleDB pipeline (JVM/HTTP/RPC metrics) + Grafana, with per-request truth in Temporal history — solid but thin, and its two headline benchmarks never trace the safety-critical path.

**9. Evaluation & Benchmarking — claude-gateway (A− vs B−).** h-apache's 988-run/0-fail benchmarks are real, reproducible, and honest about scope — but **never exercise the gate** (command-path has no LLM; chat-stress runs with the gate *off* and swaps in gpt-oss-20b). claude-gateway has a multi-layer eval stack (LLM judge + frontier cross-check + RAGAS + outcome-truth + composed hard/LLM verdict + no-human anchors) built precisely because it learned its own judge can silently die.

**10. Governance, Auditability & Traceability — claude-gateway (A− vs C−).** No contest. claude-gateway: SHA-256 tamper-evident hash-chained audit, policy-recorded-with-decision, decision provenance, standards-mapping exercises (AGT/OWASP-Agentic). h-apache: append-only Temporal history (good) undermined by an **unauthenticated, forgeable ingest path** and an audit record missing user-ID/action-ID/gate-separation.

**11. Security & Least-Agency — h-apache (B− vs C+).** h-apache's architecture is fundamentally safer *by design*: the agent box **holds no credentials**, every allowed command is base64-rewritten to a remote `rampcall` and executes on an **isolated executor** — the original never runs where the agent lives. claude-gateway runs on the agent box with a **shared `app-user` SSH cred** and broad MCP reach (NetBox/Proxmox/k8s/GitLab) — a lateral-movement axis. (Both lose points: h-apache's executor runs as root and its transport is unauthenticated-by-default; claude-gateway has no per-agent identity or egress sandbox.)

---

## 4. Honest note on h-apache's own claims

Of the three README badges, only one is literally true, and even it misleads by placement.
- **"988 runs, 0 failures"** — arithmetically sound and reproducible, but **neither benchmark exercises the safety gate**: the command sweep has no LLM in the loop; the chat-stress run has the gate *off* and uses gpt-oss-20b, not the `claude -p` agent. Gate-2 is proven only by a handful of single-shot manual checks.
- **"Phases 0–7 complete"** — aspirational; the code contradicts it (`RampConfig.java` still labels TLS "Phase 7 hardening" and the channel "Insecure … for now"). Phase 7 is functionally *deferred*.
- **"Reference implementation of the Asimov Safety Architecture"** — the clearest overclaim (see §2). *"Implements the dual-gate pattern from ASA"* would be honest; *"reference implementation"* implies a §20 conformance the repo does not hold.

**What genuinely deserves credit:** the engineering under the marketing is real, and the in-code caveats are **more honest than the README** (`gate_judge.py` admits the floor "only catches what you can pattern-match"; `architecture.md §5` concedes "observability is the actual guarantee, prevention is best-effort"). The dual-gate is correctly sequenced, the judge's statelessness is genuinely implemented and fails closed, the kill-chain kills the actor and forces a FAILED workflow, and the authoritative audit lives where the reasoning model cannot reach it. This is a clean, candid, well-instrumented reference build whose lower layers tell the truth while the top-level badges outrun them.

---

## 5. Mutual learnings (prioritized)

**① claude-gateway ← h-apache — relocate the guard onto the dispatched path.** This maps 1:1 onto claude-gateway's own declared weakness ("unified guard is OFF the dispatched path"). Today claude-gateway's risk classifier fires at *plan time*, before any untrusted content matters; once the session runs, a poisoned RAG chunk or prompt-injected alert payload can steer the live agent and **no gate re-fires against the resulting commands.** h-apache's pattern is the missing backstop: a PreToolUse judge that sees only policy + the single command (no history → structurally immune to conversational jailbreak accumulation), temp 0, fails closed, can KILL the actor — paired with a **remote/sandboxed executor** so a hijacked command never runs on the agent box with the shared cred. claude-gateway already owns the right pieces (deterministic floor, 85-pattern taxonomy, hash-chained audit); it needs to *move the guard down* and add an isolated executor. This closes the no-sandbox and shared-credential blast-radius gaps in one move. **Adopt the pattern, not h-apache's implementation** — theirs is bypassable (unauthenticated transport; the only committed config makes judge == reasoning model). This overlaps AGT-benchmark real-gaps #1–2 (`agt-benchmark-2026-07-01.md`).

**② h-apache ← claude-gateway — self-monitor the safety machinery.** h-apache's gate is best-effort and unwatched: the audit swallows failures at three points, `gateOutcome` can under-report a KILL via a 3s race, the gate is never load-tested, and there is no dead-man/SLO layer — a dead judge or a dropped kill would be **invisible** (this is exactly the "run-but-silently-fail" dark class claude-gateway learned when its own judge sat dead ~3 weeks). To govern a fleet unattended it needs: (a) guaranteed + reconciled audit delivery; (b) a dead-man + synthetic-canary + judge-scored-fraction layer; (c) as table-stakes, **wire the mTLS/HMAC the ramp library already ships but leaves disabled**, and drop the executor off root — a self-monitored gate is worthless if the unauthenticated Dispatcher hop lets an adversary route around it and forge the audit that monitors it.

**③ Both — adversarially test the safety path.** Neither system has ever exercised its LLM judge under a floor-evasion + prompt-injection corpus (h-apache benchmarked with the gate off; claude-gateway ingests untrusted alert/Matrix/RAG content into context un-fuzzed). A shared evasion/injection suite is the highest-leverage joint investment — and the biggest gap this benchmark itself left open. *(Verified concretely: h-apache's 4-regex floor is bypassed by `rm -rf --no-preserve-root /`, `mke2fs /dev/sda`, `cat /dev/zero > /dev/sda`, and a renamed fork bomb — the floor catches only canonical forms, which the repo's own docs concede.)*

---

## 6. Bottom line

**claude-gateway is the more mature system (B+ vs B−, 8 dimensions to 3)** — it out-classes h-apache on everything a system needs to run a real fleet unattended: liveness/self-healing, observability, evaluation, governance, and reversibility-keyed autonomy. **h-apache is the better-architected safety kernel** — it wins durability, actor-termination, and least-agency because it made the one architectural choice claude-gateway deferred: **gate every action, synchronously, before it runs, on a box that holds no credentials.**

The verdict is not "one is better." It is that **h-apache's per-command dual-gate on the dispatched path is the single most valuable thing claude-gateway is missing**, and **claude-gateway's self-monitoring + tamper-evident governance is the single most valuable thing h-apache is missing.** Neither has adversarially tested its safety path. On ASA conformance, both fall short of the letter — and the spec itself is a self-authored, non-IETF-endorsed design manifesto whose "reference implementation" conforms to only half of it.

---

## Decision log (append-only — never rewrite)

- **2026-07-03 — Benchmark produced.** From a 32-agent adversarial workflow (`wf_ed67da81-742`, 3.55M tokens, 0 agent errors). Ground-truth facts (dual-gate structure, HMAC absence, root executor, mTLS-available-but-off, 4/8 ASA) independently verified by direct source reads before and cross-checked after the workflow. One dimension (Orchestration Topology) had its winner corrected by the verify pass. **No code changed in either repository.**
- **2026-07-03 — Adoption recommendation recorded; IMPLEMENTATION POSTPONED pending further operator orders.** The single highest-value idea surfaced is **a stateless per-tool-call judge on the dispatched path** — a PreToolUse hook on the running `claude -p` that re-judges each command with zero conversation history (temp 0, fail-closed, KILL-capable). It maps 1:1 onto our declared "unified guard is off the dispatched path" weakness and onto the shared-`app-user`-cred / no-egress-sandbox blast-radius gaps (AGT-benchmark real-gaps #1–2, `docs/agt-benchmark-2026-07-01.md`). Proposed phasing: **Phase 1** = the PreToolUse stateless judge, reusing pieces we already own (deterministic floor + 85-pattern rejection taxonomy + the dark intermediate semantic rail + the SHA-256 hash-chained audit) with a separate judge model — high value, low friction; **Phase 2** = a credential-less / sandboxed executor + egress control + per-agent identity — harder for us than for h-apache because our agent's job is to touch prod. Runner-up: adopt h-apache's guaranteed kill-the-**actor** (process-tree SIGKILL of the dispatched session; ours is a tripwire). Cost to weigh: +1 judge call per tool invocation, mitigated by the floor fast-path + async judging for operator-designated low-risk classes. **Per operator directive on this date, this is recorded as a benchmark + recommendation only — NO code, workflow, or config was changed, and no build was started. Implementation awaits explicit further orders (a scoped YouTrack epic + integration design is offered but NOT begun).** Same posture as the AGT benchmark: gap recorded, implementation postponed.
