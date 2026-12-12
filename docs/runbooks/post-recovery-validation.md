# Runbook: Post-Recovery Validation

**Runbook ID:** RB-PRV-001
**Last Updated:** 2026-12-12
**Exercise Program Reference:** docs/exercise-program.md

---

> **Current baseline required.** Counts, addresses and example commands below originate in the April exercise baseline. Compare them with current inventory and the dated pre-exercise snapshot before use; they are not universal topology targets. A down host intentionally retired before the exercise is not a recovery failure. Read-only inspection does not authorize an infrastructure change.

## 1. Overview

This runbook provides the universal post-recovery validation checklist used after every chaos exercise, regardless of type. It ensures that the system has fully returned to its baseline state before the exercise is marked as complete.

Every chaos exercise must conclude with this checklist. An exercise is not considered complete until all applicable checks pass.

---

## 2. Tunnel Status Verification

Verify every tunnel required by the current pre-exercise baseline is in its expected state. The nine-tunnel list below is a historical example; do not activate an intentionally retired or standby tunnel to match it.

**Command:**
```bash
python3 scripts/vpn-mesh-stats.py
```

**Manual verification per tunnel:**
```bash
# NL ASA tunnels:
ssh operator@10.0.181.X
show interface vti-nl-gr-freedom
show interface vti-nl-gr-xs4all
show interface vti-nl-no-freedom
show interface vti-nl-no-xs4all
show interface vti-nl-ch-freedom
show interface vti-nl-ch-xs4all

# GR ASA tunnels (via stepstone):
ssh -J root@gr-pve01 operator@<grasa01-ip>
show interface vti-gr-no-inalan
show interface vti-gr-ch-inalan

# FRR transit:
ssh -i ~/.ssh/one_key operator@198.51.100.X sudo vtysh -c "show interface vti-nl-gr-frr"
```

**Expected result:** Every required active tunnel is UP/UP. Intentionally inactive or standby tunnels match the authorized baseline.

<!-- VALIDATE: required_tunnels_match_baseline == true -->
Use the exercise's agreed recovery deadline (historical target: 120 seconds). Investigate any required active tunnel still down; elapsed time does not establish recovery.

---

## 3. BGP Peer Count

Verify the full iBGP mesh is established.

**Command:**
```bash
ssh -i ~/.ssh/one_key operator@198.51.100.X sudo vtysh -c "show bgp summary"
ssh -i ~/.ssh/one_key operator@198.51.100.X sudo vtysh -c "show bgp summary"
```

**Expected result:** The required peer identities and sessions match the authorized baseline. The former 22-peer / 90-second target is an April example, not a current topology fact. A total alone can hide a missing required peer.

<!-- VALIDATE: required_bgp_peers_match_baseline == true -->
Investigate missing peers and their tunnel status against the exercise's agreed deadline.

**Check for stuck peers:**
```bash
# Look for peers in Active, Connect, or OpenSent state:
ssh -i ~/.ssh/one_key operator@198.51.100.X sudo vtysh -c "show bgp summary" | grep -E "Active|Connect|OpenSent"
```

If peers are stuck, the underlying tunnel likely has an IKE SA issue. Check swanctl:
```bash
ssh -i ~/.ssh/one_key operator@198.51.100.X sudo swanctl --list-sas
```

---

## 4. HTTP Reachability

Resolve the current monitored endpoints and their expected HTTP responses from configuration. The examples below must be checked before use.

**Endpoints to check:**
```bash
# NL DMZ:
curl -sS -o /dev/null -w "%{http_code}" https://example.net
curl -sS -o /dev/null -w "%{http_code}" https://cubeos.example.net
curl -sS -o /dev/null -w "%{http_code}" https://meshsat.example.net
curl -sS -o /dev/null -w "%{http_code}" https://mulecube.example.net

# GR DMZ:
# (equivalent GR endpoints)

# Internal services:
curl -sS -o /dev/null -w "%{http_code}" https://n8n.example.net
curl -sS -o /dev/null -w "%{http_code}" https://grafana.example.net
```

**Expected result:** Every required endpoint returns its configured successful response and content check. Authentication redirects and deliberately restricted endpoints may have an expected status other than 200.

<!-- VALIDATE: required_http_targets_pass == true -->
Record per-target results against the agreed deadline; a count of four successes cannot establish that all required services recovered.

---

## 5. Container Health

Verify all DMZ containers are running on both hosts.

**NL DMZ:**
```bash
ssh -i ~/.ssh/one_key operator@nl-dmz01 pct list
```

**GR DMZ:**
```bash
ssh -i ~/.ssh/one_key operator@gr-dmz01 pct list
```

**Expected result:** Every container required to be running in the pre-exercise baseline is running and passes its service checks. Intentionally stopped or retired containers remain so.

<!-- VALIDATE: required_containers_pass == true -->
A count of running containers is insufficient. Investigate missing required services; use the authorized recovery procedure for the specific VMID. This checklist does not authorize starting an arbitrary stopped container.

**Check for crash loops:**
```bash
# On the DMZ host, check container logs for repeated restarts:
journalctl -u pve-container@<vmid> --since "1 hour ago" | grep -c "Start"
```

If a container has restarted more than 3 times in the past hour, it may be in a crash loop. Investigate container logs before marking the exercise complete.

---

## 6. Restore the authorized suppression baseline

Inspect the current suppression state and the dated pre-exercise snapshot. The presence of `~/gateway.maintenance` is not by itself a recovery failure: the operator may deliberately retain the master switch for the TG ownership policy or a longer maintenance window.

```bash
# Read-only inspection on the authorized gateway host:
ls -la ~/gateway.maintenance ~/chaos-state/chaos-active.json
```

Remove only suppression that this specific exercise created, through its owning controller, after confirming ownership and the authorized final state. Do not delete the global maintenance marker because an old checklist says it should be absent. If the baseline/owner is unknown, record the unresolved check and ask the infrastructure owner; do not infer permission from elapsed time.

Verify any exercise-specific cooldown from the active configuration; the old 15-minute figure is not a universal rule. Record before/after state and the actual evidence that ordinary monitoring and its intended alert delivery work.

<!-- VALIDATE: suppression_matches_authorized_baseline == true -->
Completion means the authorized baseline is restored, including any deliberately retained suppression. It does not mean every suppression file is absent.

## 7. Prometheus Metrics Normalization

Verify that Prometheus metrics have returned to normal ranges.

**Key metrics to check in Grafana:**

1. **VPN tunnel status:** required active tunnel_up gauges = 1; deliberate standby matches baseline
2. **BGP peers:** required peer identities/sessions match the current baseline
3. **HTTP probe success:** required configured probes succeed
4. **Container up:** required running containers and their service checks pass
5. **Latency:** No anomalous latency spikes persisting after exercise

**Read-only metric check:** resolve the current Prometheus endpoint from live inventory/configuration. The former `nl-pve01:9090` example is withdrawn because that host is retired. Query the actual service and inspect each required target/value against the pre-exercise baseline. Counting occurrences of the string `"1"` is not a health check and can include unrelated values. Do not start a retired host to satisfy this document.

<!-- VALIDATE: prometheus_normal == true within 300s -->
All Prometheus metrics must return to baseline within 300 seconds (5 minutes) of recovery. Some metrics (especially rate-based counters) may take a full scrape interval (15-30s) to normalize.

---

## 8. ASA Shun Table Cleanup

Verify that no chaos-related shun entries remain on either ASA.

**NL ASA:**
```bash
ssh operator@10.0.181.X
show shun
```

**GR ASA (via stepstone):**
```bash
ssh -J root@gr-pve01 operator@<grasa01-ip>
show shun
```

**Expected result:** No exercise-created shun entry remains unless the authorized final state explicitly requires it; pre-existing legitimate security blocks are preserved.

If shun entries exist, compare them with the pre-exercise snapshot and identify their owner. Do not clear the whole shun table: legitimate security blocks may predate the exercise. Remove only an attributable exercise entry through the approved recovery procedure; otherwise retain it and record the unresolved check.

<!-- VALIDATE: shun_matches_authorized_baseline == true -->
Record the comparison and any unresolved ownership. A nonzero total alone is not a failure; elapsed time never authorizes clearing legitimate blocks.

---

## 9. LibreNMS Alert Check

Verify that LibreNMS is not reporting any alerts related to the exercise.

**NL LibreNMS:**
```bash
curl -sk -H "X-Auth-Token: $LIBRENMS_NL_TOKEN" \
  https://nl-nms01.example.net/api/v0/alerts?state=1
```

**GR LibreNMS:**
```bash
curl -sk -H "X-Auth-Token: $LIBRENMS_GR_TOKEN" \
  https://gr-nms01.example.net/api/v0/alerts?state=1
```

**Expected result:** No active alerts for devices involved in the exercise. Pre-existing alerts unrelated to the exercise are acceptable.

<!-- VALIDATE: exercise_related_librenms_alerts == 0 -->
Use the configured polling cycle and agreed recovery deadline. Preserve unrelated alerts. A cleared alarm alone does not establish recovery without service checks.

---

## 10. Corosync Cluster Health

After any exercise that affects inter-site connectivity, verify Corosync cluster health.

**NL PVE cluster:**
Use a currently active, authorized NL PVE node from live inventory and run `pvecm status` there. The former `nl-pve01` command is withdrawn; do not start a retired node to satisfy this check.

**GR PVE cluster:**
```bash
ssh -i ~/.ssh/one_key root@gr-pve01 pvecm status
```

**Expected result:** Quorum is established and all nodes required by the current baseline are online. Planned maintenance and retired nodes must be evaluated against that baseline.

<!-- VALIDATE: cluster_healthy == true within 120s -->
Use the agreed recovery deadline; investigate required nodes still offline and verify current Corosync connectivity. Do not copy the topology or repair actions from the historical incident without matching the current environment.

---

## 11. VPN Mesh Stats API

Run the mesh stats API to get a comprehensive tunnel status snapshot.

**Command:**
```bash
python3 scripts/vpn-mesh-stats.py
```

**Expected result:** Required tunnels and latency match the current baseline. Intentionally standby or inactive tunnels retain their authorized state.

<!-- VALIDATE: mesh_status == healthy within 120s -->
The mesh stats output must show all tunnels healthy. Standby tunnels are acceptable only if they were intentionally in standby before the exercise.

---

## 12. Final Sign-off Checklist

| Check | Status | Notes |
|-------|--------|-------|
| Required VPN tunnels match baseline | [ ] | |
| Required BGP peer identities/sessions restored | [ ] | |
| Required HTTP targets pass configured checks | [ ] | |
| Required DMZ containers/services pass | [ ] | |
| Maintenance suppression matches authorized baseline | [ ] | |
| Exercise state reconciled through its owning controller | [ ] | |
| Prometheus metrics normal | [ ] | |
| ASA shun tables match authorized baseline | [ ] | |
| Exercise-related LibreNMS alerts resolved | [ ] | |
| Corosync clusters healthy | [ ] | |
| Mesh stats healthy | [ ] | |

Record the actual exercise result and unresolved checks through the owning exercise workflow. A failed or unknown required check cannot be recorded as PASS. Database writes and any completion message follow that workflow's authorization; this document alone does not authorize them.

---

## 13. Troubleshooting Common Issues

### Tunnel stuck DOWN after recovery

1. Check IKE SA: `swanctl --list-sas` on VPS
2. Reload swanctl: `sudo swanctl --load-all` on VPS
3. Check ASA shun table: `show shun` -- VTI endpoints may be shunned
4. Check ASA connection table: stale connections can route traffic incorrectly (see Corosync split incident)
5. If all else fails, use `vti-freedom-recovery.sh` script

### BGP peers not recovering

1. Check underlying tunnel status first -- BGP needs the tunnel
2. Verify next-hop-self force is configured on route reflectors
3. Check BFD status: `show bfd peers` on FRR
4. NEVER clear BGP or restart FRR on VPS

### Containers not restarting

1. Check Proxmox host health: `pveversion`, `pvecm status`
2. Check storage availability: containers need their storage backend
3. Manual start: `pct start <vmid>`
4. Check for resource exhaustion (OOM): `dmesg | tail -20`

### Lingering alerts

1. Wait for full polling cycle (up to 300s for LibreNMS)
2. Check if the alert condition is genuinely resolved
3. Manually acknowledge in LibreNMS if the alert is stale
4. Verify Prometheus targets are being scraped: check `up` metric

## Revision note — 12-12-2026

Preparedness review LR31 identified a conflict with the deliberate maintenance-master-switch policy and a retired-host example. Corrected suppression cleanup, withdrawn the old Prometheus host/string-count check, and removed blanket shun-table clearing. Documentation correction only: no marker deletion, network change, host start or recovery exercise performed. Historical numeric examples still need a current baseline before use.

Follow-up consistency pass: final sign-off fields and machine-readable predicates now preserve the same authorized baseline; removed the remaining retired-node command and unconditional numeric topology targets. No recovery action was performed.
