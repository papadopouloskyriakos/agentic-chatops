# Post-mortem — nl-pve03 NVMe failure and 11-hour outage (2026-08-06)

**Status:** Resolved 14:04 UTC · **Tracking:** IFRNLLEI01PRD-2273 (kept OPEN for drive replacement)
**Author:** claude-gateway (agent) · **Severity:** SEV-1 (hypervisor down, 29 guests offline)
**Data loss:** None. `rpool` reports `errors: No known data errors` throughout.

---

## 1. Executive summary

At **02:27:31 UTC** one of the two NVMe drives in `nl-pve03`'s ZFS boot mirror (`rpool`) suffered a controller lockup. ZFS correctly degraded the mirror and the host **kept running normally** — this was a survivable, single-disk event.

At **~02:47 UTC** the agent (me) attempted a remote "software revive" of the wedged controller by detaching it from the PCIe bus via sysfs. **This hung the host.** The journal stops at **02:48:25 UTC** with no panic and no shutdown sequence. All 29 guests went down. This action converted a degraded-but-serving hypervisor into a full outage and is the direct cause of the downtime.

Recovery then took ~11 hours, but **not because of the drive**. Two pre-existing latent misconfigurations, both invisible until hardware was removed, blocked every boot:

1. **PCI bus renumbering redirected address-pinned passthrough config onto the wrong hardware.** After the dead drive was physically pulled, a `driver_override=vfio-pci` landed on the **surviving rpool disk** and on **one NIC port of the LACP bond**, making perfectly healthy hardware invisible to its drivers.
2. **The boot loader was installed on only one mirror member — the disk that died.** The survivor's EFI partition had never been synced, so the machine fell back to it and booted a **kernel from July 2024**, whose modules no longer exist on disk. Without `bonding.ko` the LACP bond could not form, so the host had no network.

Both were latent for a long time and would have caused an equally severe outage on any future disk failure, independent of the agent's error.

---

## 2. Impact

| | |
|---|---|
| **Hypervisor down** | 02:48:25 → 13:50:10 UTC (**11 h 02 m**) |
| **Guests offline** | 02:48:25 → 14:00:15 UTC (**11 h 12 m**), 29 guests (8 VMs + 21 LXC) |
| **User-visible smart-home / NFS outage** | 02:48 → ~03:47 UTC (**~59 min**) — ended early by repairing the stalled HA failover |
| **Kubernetes** | 4 of 7 NL nodes NotReady (`nlk8s-ctrl03`, `node02/03/04`); etcd held quorum 2/3, cluster stayed up on one worker |
| **Data loss** | **None** |
| **Redundancy** | `rpool` still has **no redundancy** until the failed drive is replaced |

Affected guests included `nl-gpu01`, `nlk8s-ctrl03`, `nlk8s-node02/03/04`, `nlcl01file02` (NFS/DRBD), `nl-iot02` (Home Assistant), `nlnc02`, `nlcl01mariadb02`, `nlproxysql02`, `nlfrigate01`, and others.

---

## 3. Timeline (UTC, 2026-08-06)

### Phase 1 — Hardware failure (host still serving)

| Time | Event |
|---|---|
| 02:27:31 | First NVMe I/O timeouts on `nvme1` (Kingston FURY Renegade 4 TB, SN `50026B72836D1738`, `0000:02:00.0`) |
| 02:28:01 | Controller reset attempted |
| 02:29:32 | `Device not ready; aborting reset, CSTS=0x1` |
| 02:31:13 | Function-Level Reset fails after 65 s; kernel disables the device (`-25`) |
| 02:31:14 | ZFS marks the vdev `REMOVED`; `rpool` `DEGRADED`, **0 errors** |
| 02:31:43 | ZED alert email sent to operator (via `nlsmtp-gpg01`, PGP — normal path) |

Host uptime at this point: **144 days**. Everything except the dead disk was healthy.

**Verbatim kernel evidence:**

```
Aug 06 02:27:31 nvme nvme1: I/O tag 642 (c282) opcode 0x2 (I/O Cmd) QID 6 timeout, aborting req_op:READ(0)
Aug 06 02:28:01 nvme nvme1: I/O tag 642 (c282) opcode 0x2 (I/O Cmd) QID 6 timeout, reset controller
Aug 06 02:29:32 nvme nvme1: Device not ready; aborting reset, CSTS=0x1
Aug 06 02:31:13 nvme 0000:02:00.0: not ready 65535ms after FLR; giving up
Aug 06 02:31:13 nvme nvme1: Disabling device after reset failure: -25
Aug 06 02:31:13 zio pool=rpool vdev=/dev/disk/by-id/nvme-eui.00000000000000000026b72836d17385-part3 error=5
Aug 06 02:31:14 resource.fs.zfs.statechange / resource.fs.zfs.removed
```

Pool state immediately after — note the healthy survivor and clean error count:

```
  pool: rpool                                        state: DEGRADED
    mirror-0                                           DEGRADED
      nvme-eui...26b72836d17385-part3                  REMOVED
      nvme-eui...26b72836d17585-part3                  ONLINE
errors: No known data errors
```

### Phase 2 — The action that caused the outage

| Time | Event |
|---|---|
| ~02:37–02:46 | Agent triage: confirmed controller lockup, survivor healthy (0 media errors, 22 % wear, 58 °C) |
| ~02:46 | Agent proposed 3 options; operator selected **"1. Software revive attempt"** |
| **~02:47** | Agent ran on the **live host**: `echo 1 > /sys/bus/pci/devices/0000:02:00.0/remove` then `echo 1 > /sys/bus/pci/rescan` |
| 02:48:25 | **Last journal entry ever written on that boot.** No panic, no shutdown — hard hang |
| ~02:49 | SSH: `No route to host`. Cluster shows `nl-pve03` offline (5/6 votes, still quorate) |
| 02:52 | Agent enables gateway maintenance mode to suppress the alert storm |
| 02:54 | IFRNLLEI01PRD-2273 filed |

**Evidence the host hung rather than rebooted or panicked** — boot `-3` simply stops mid-session-teardown:

```
IDX BOOT ID                          FIRST ENTRY                 LAST ENTRY
 -3 83283c2246a24e78...  Sat 2026-04-11 08:40:42 UTC  Thu 2026-08-06 02:48:25 UTC
```

```
Aug 06 02:48:25.241993 systemd-logind[1500]: Removed session 1176425.
Aug 06 02:48:25.299815 systemd[1]: Removed slice user-0.slice - User Slice of UID 0.
<journal ends — no further entries, no oops, no shutdown target>
```

**Why this was the wrong call:** the controller had already refused both a controller reset *and* a Function-Level Reset. When FLR has failed, the device is not in a state where config-space teardown can be completed safely; removing it can wedge the PCIe root complex and take the machine with it. The correct action was to accept the degraded mirror — which was serving fine — and schedule a true power-cycle in a maintenance window.

### Phase 3 — Recovery attempts, including two that did nothing

| Time | Event |
|---|---|
| 02:58–02:59 | AMT power OFF→ON attempted. **No-op** — this Dell's AMT refuses every power-off opcode (5/6/8/9 → `rc=2`); only `PowerState 10` (Master Bus Reset, a *warm* reset) is accepted |
| 03:08 | Master Bus Reset issued (`rc=0`) → host reaches `(initramfs)`, cannot import `rpool` |
| ~03:20 | "Cold drain" performed via PDU outlet 9. **No-op** — the outlet label was stale; `nl-pve03` had been moved to direct mains because the UPS couldn't carry it. An empty outlet was cycled and verified |
| 03:44–03:47 | Agent repairs the **stalled HA failover** (see §5) — Home Assistant, MQTT, Zigbee, NFS restored on surviving nodes. **User-visible outage ends here** |
| ~12:30 | Operator performs a genuine 60 s mains unplug. Host boots further, then freezes; a subsequent AMT reset returns it to `(initramfs)` |
| 12:39:39 | A boot got far enough to import the pool and resilver 8.42 G in 10 s with 0 errors, then froze |
| ~13:00 | Operator physically removes the failed drive. Still only one NVMe visible |

### Phase 4 — Root cause found and fixed

| Time | Event |
|---|---|
| ~13:10 | Agent establishes remote console via **AMT KVM** (MeshCommander headless + Playwright; AMT 16 no longer offers VNC/5900) |
| 13:15 | Console diagnostics: survivor is present at `0000:05:00.0` (renumbered from `06:00.0`), class `0x010802`, BARs assigned, power active — but **no driver bound** and `bind` fails `ENODEV` **with zero kernel log output** |
| 13:20 | **Root cause #1 found:** `cat /sys/bus/pci/devices/0000:05:00.0/driver_override` → `vfio-pci` |
| 13:22 | Override cleared → `nvme` binds instantly → `nvme1n1 p1 p2 p3` appears → `zpool import -N rpool` succeeds → boot continues |
| 13:29 | Host boots to login, but **no network**. `vmbr0` has zero ports, no routes |
| 13:35 | Same fault on the NIC: `0000:04:00.0/driver_override = vfio-pci`. Cleared, `ixgbe` bound, `enp5s0f0` returns |
| 13:38 | `ifreload` still fails: `modprobe: FATAL: Module bonding not found in directory /lib/modules/6.5.13-6-pve` |
| 13:40 | **Root cause #2 found:** running kernel is **6.5.13-6-pve (2024-07-26)** on a PVE **9.1.9** system. `/etc/kernel/proxmox-boot-uuids` contains only `AD73-E8F8` — the ESP on the **failed** drive |
| 13:41 | Temporary management IP placed on the AMT NIC (that switch port is untagged VLAN 10) → SSH restored |
| 13:46 | ESP backed up, then `proxmox-boot-tool clean` + `init /dev/nvme1n1p2` + refresh → current kernels installed |
| 13:50 | Reboot into **6.17.13-3-pve**. `bond0` forms with both slaves; all VLAN interfaces get their addresses |
| 14:00 | Guest autostart completes: **8 VMs + 21 LXC running**, no failures |
| 14:02 | `nlcl01file02` passthrough corrected (`0000:03:00` → `0000:02:00`), VM restarted, DRBD `UpToDate` both sides |
| 14:04 | Final verification green; suppression removed |

---

## 4. Root cause analysis

### Trigger — NVMe controller lockup (hardware)

Kingston FURY Renegade 4 TB (Phison E18), SN `50026B72836D1738`, firmware `EIFK31.7`. Symptoms are a classic controller firmware lockup: I/O timeouts, failed controller reset, failed FLR, device disabled. Config space still answered while the controller never came ready. It never returned through any reset or power cycle and is an RMA candidate.

This alone was **not** an outage. ZFS degraded the mirror and the host kept serving.

### Cause #1 (agent error) — sysfs PCIe removal on a live host

Detaching an already-wedged controller from the PCIe bus hung the machine. This is what turned a degraded system into an 11-hour outage.

**Standing rule adopted:** *never* `echo 1 > /sys/bus/pci/devices/<addr>/remove` a wedged NVMe controller on a live host once FLR has failed. Accept degradation; schedule a real power-cycle.

### Cause #2 (latent) — PCI renumbering redirected address-pinned configs

Removing the failed drive renumbered the bus:

| Device | Before | After |
|---|---|---|
| Passthrough NVMe (`…7CD7`) | `03:00.0` | `02:00.0` |
| X550 NIC (host bond) | `04:00.x` | `04:00.x` (unchanged) |
| **rpool survivor (`…1758`)** | `06:00.0` | **`05:00.0`** |

Configuration pinned to raw addresses then applied to the wrong devices — a `driver_override=vfio-pci` on the rpool survivor and on NIC port 0, and VM `VMID_REDACTED`'s `hostpci0: 0000:03:00`, which now pointed at a Realtek card reader.

**Why it was so hard to diagnose:** `driver_override` makes the driver core refuse to match any other driver, and it does so **silently** — `bind` returns `ENODEV` and probe is never called, so nothing appears in `dmesg`. Meanwhile the device reports perfect health. This reads exactly like dead hardware. Several hours were spent on that false hypothesis, including physically pulling a healthy drive.

The overrides did **not** recur after booting the current kernel, which points at the stale 2024-vintage boot chain as their source. This remains the one item not proven conclusively.

### Cause #3 (latent) — boot loader installed on only one mirror member

`/etc/kernel/proxmox-boot-uuids` listed only `AD73-E8F8`, the ESP on the drive that failed. The survivor's ESP (`AD74-14F3`) had never been synced. UEFI fell back to it and booted a **July 2024 kernel** whose module tree had since been purged, so `bonding.ko` and the vfio modules were simply absent → no `bond0` → `vmbr0` with no ports → no management IP.

This presents as "the server has no network" with nothing pointing at the kernel. **This failure was inevitable on any future failure of that specific disk**, regardless of the agent's error.

---

## 5. Collateral finding — stalled HA failover (fixed)

While setting up alert suppression, the agent found Home Assistant down: the IoT failover had **not** completed. Chain: `nlcl01file01` had SBD-rebooted during the crash and came up without DRBD quorum; NFS therefore never started; the IoT stack's mounts failed.

DRBD 9 will not grant quorum to a partition that never had it, even when a diskless tiebreaker joins afterwards (deliberate anti-split-brain behaviour). With the local disk `UpToDate` and the peer provably dead, quorum was overridden at runtime (`drbdsetup resource-options r0 --quorum=off`, config untouched), the arbiter's diskless DRBD started, Pacemaker promoted, and NFS + the full IoT stack came back at ~03:47.

Quorum was restored to `majority` (`drbdadm adjust r0`) after `nlcl01file02` returned and both sides showed `UpToDate`.

---

## 6. What went well

- **ZFS did its job.** Zero data loss, zero checksum errors, clean 10-second resilver.
- **The cluster degraded gracefully** — corosync stayed quorate (5/6), etcd held 2/3, K8s kept running on the surviving worker.
- **Persistent journals survived**, which made an evidence-based post-mortem possible.
- **Remote hands were never required for the fix itself.** Once diagnosed, everything was repaired over AMT KVM and SSH.
- **The HA stack recovered** (with a nudge), keeping the user-visible outage to ~59 minutes out of 11 hours.

## 7. What went wrong

- **A destructive action was taken on a live production hypervisor** where the safe option (leave it degraded) was available.
- **Two no-op "recoveries" were reported as performed** — an AMT power-cycle that the hardware silently refused, and a PDU outlet cycle on a stale label. Both were verified only at the control plane (`rc=0`, outlet reads OFF), not at the target. Roughly 9 hours were lost partly to believing the power drain had already been tried.
- **A healthy drive was diagnosed as dead** and physically removed on that basis.
- **Latent single points of failure went undetected for months** (single ESP; address-pinned passthrough).
- **Central syslog for this host stopped on 2026-04-22** (~3.5 months), so the authoritative off-host command record for 02:47 does not exist.

---

## 7b. Warranty / RMA status

The failed drive is **in warranty**; the RMA was **approved and the drive shipped to Kingston** (timeline below, updated 2026-08-14).

**Status timeline:**

| Date (2026, UTC) | Event |
|---|---|
| 08-06 18:52 | Case `00706345` opened with Kingston EU |
| 08-07 09:29 | Kingston asked for revision number, working duration, photos + invoice — answered same day (revision `9907477-036.A00G`, both-side photos, Amazon.de invoice) |
| 08-07 12:44 | Case transferred to the RMA team (eureturns@kingston.eu); shipping address + phone confirmed 13:34 |
| 08-10 07:31 | **Replacement authorised** — `SFYRDK/4000G` ×1. Return at own cost to: IE RMA team, Kingston Technology International Ltd., Stratus House, Unit 1, IDA College Park, Blanchardstown Road North, Dublin, D15 PEC4, Ireland. Case number on the outer packaging; RMA number valid 15 working days; replacement released ≤10 working days after warehouse receipt+check |
| 08-14 14:26 | **Drive shipped** — PostNL registered, track & trace `LW038611611NL` |

**Data disposition resolved:** Kingston's authorisation states the device "may be destroyed in accordance with Kingston's internal procedures. No data is accessed or retained by Kingston." The drive was shipped unerased on that basis (see the unerasable note below).

**Next:** track `LW038611611NL` to Dublin; chase eureturns@kingston.eu if no replacement dispatch notice by ~2026-09-04. On arrival, action items #1 and #2 (§8) apply unchanged.

Original claim facts:

| | |
|---|---|
| **Part** | Kingston FURY Renegade 4 TB **with heatsink** — P/N `SFYRDK/4000G` |
| **Serial** | `50026B72836D1738` |
| **Firmware** | `EIFK31.7` |
| **Purchased** | **2025-03-14**, Amazon.de order **`302-3453799-1801146`** (dispatched 03-15) |
| **Age at failure** | ~17 months |
| **Kingston case** | **service request `00706345`**, opened 2026-08-06 18:52 UTC, 48 h response target |
| **Invoice** | Amazon *Your Orders → Invoice* — Amazon.de does not email invoices, so it is not in the mail archive |

**Two warranties apply, and both are live.** Kingston's is a 5-year limited warranty, hence the manufacturer RMA. Separately the drive is still inside the **EU two-year statutory seller warranty**, so Amazon retains liability; in the support chat Amazon confirmed in writing that they remain available if Kingston does not resolve it. Keep that transcript — after 12 months the burden of proof sits with the buyer, so the evidence below is what carries the claim.

**Fault description used for the claim** (the wording matters — see below): the drive is dead and no longer detected in BIOS, `lspci` or `nvme list`, after reseating in a different M.2 slot and a full power drain; SMART is unreadable because the device does not respond; the two identical drives in the same host are unaffected.

⚠ **Do not describe this as "controller failure" unqualified in a support conversation.** In NVMe terms the controller is a chip on the SSD's own PCB, and the vendor's own troubleshooting script lists "failed controller or degraded NAND" as the drive's failure mode — but a support agent can read it as the *customer's* host controller and deflect. State that the **drive** is undetected and that the slot and motherboard were already ruled out.

⚠ **The drive ships back unerasable.** `rpool` was **not encrypted** (`zfs get encryption rpool` → `off`) and the controller is dead, so the drive cannot be sanitised before return and leaves holding readable data. This is a conscious acceptance, not an oversight — worth deciding deliberately on any future RMA, and an argument for encrypting rpool on the replacement.

**Prior art:** an earlier NVMe (a Kingston NV3, order `404-6828951-7943566`) was returned to Amazon on 2024-12-20 and refunded 2025-01-21 — that route worked because it was inside Amazon's return window, which this drive is not.

## 8. Action items

| # | Action | Priority | Owner |
|---|---|---|---|
| 1 | Replace failed drive SN `50026B72836D1738` (Kingston RMA `00706345` open, §7b); run **both** `zpool replace` **and** `proxmox-boot-tool init <new ESP>` | **P0** | Operator |
| 2 | After the replacement, PCI addresses shift again — re-verify `hostpci0` on VM `VMID_REDACTED` against live `lspci` before guests autostart | **P0** | Operator + agent |
| 3 | Audit all 6 PVE hosts: `proxmox-boot-tool status` must list one ESP **per boot-mirror member** | **P1** | Agent (offered) |
| 4 | Audit every `hostpci` entry estate-wide; migrate off raw PCI addresses where possible | **P1** | Agent |
| 5 | Restore central syslog forwarding from `nl-pve03` (dead since 2026-04-22) | **P1** | Agent |
| 6 | Add monitoring for "running kernel ≠ newest installed kernel" — would have caught cause #3 years earlier | **P2** | Agent |
| 7 | Fix stale physical-infrastructure documentation: PDU outlet 9 is labelled for this host but the host is on direct mains | **P2** | Operator |
| 8 | Evaluate firmware update for the survivor: failed + surviving drives on `EIFK31.7`, passthrough drive on `EIFK51.2` | **P2** | Operator |
| 9 | Consider a per-host serial console / IP-KVM path that does not depend on AMT's restricted opcode set | **P3** | Operator |

---

## 9. Lessons recorded as standing rules

1. **Never sysfs-remove a wedged NVMe controller on a live host** after FLR has failed.
2. **A control-plane success is not proof of a physical effect.** `rc=0` from AMT and an outlet reading "OFF" both lied. Verify at the target — did it actually lose power?
3. **`bind` failing `ENODEV` with no `dmesg` line means a driver-match/override problem, not dead hardware.** Check `driver_override` *first*.
4. **Adding or removing any PCIe device renumbers the bus** and silently redirects every address-pinned config.
5. **On a boot mirror, `zpool replace` is only half the job** — the ESP must be initialised on the new disk too.
6. **DRBD:** a freshly joined diskless tiebreaker does not restore quorum to a partition that never had it.

---

## 10. Appendix — verified final state (14:04 UTC)

```
kernel                6.17.13-3-pve
rpool                 DEGRADED (survivor ONLINE) — errors: No known data errors
guests                8 VMs + 21 LXC running, 0 start failures
cluster               Quorate, 6/6 votes
kubernetes            7/7 nodes Ready
network               bond0 LACP up, both slaves; vmbr0.10/.87/.88 addressed
FISHA                 3/3 online, NFS serving, DRBD UpToDate both sides, quorum=majority
IoT (HAHA)            9/9 resources started, Home Assistant HTTP 200
boot                  ESP AD74-14F3 registered (6.14.11-6, 6.17.2-2, 6.17.13-3)
suppression           maintenance mode + 4 Alertmanager silences cleared
```

**Reference material:** `memory/pve03_nvme_hang_pcie_remove_crash_20260806.md` (full investigation trail, including hypotheses that proved wrong), `memory/amt_oob_access_all_sites_20260806.md` (AMT/PDU access + working KVM automation), and standing rules `feedback_pci_renumbering_breaks_address_pinned_configs`, `feedback_single_esp_on_one_mirror_member`, `feedback_drbd_diskless_tiebreaker_no_quorum_regain`.
