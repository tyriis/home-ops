---
status: accepted
date: 2026-12-19
decision-makers: [tyriis]
---

# Replace TrueNAS with a NixOS ZFS NAS host

## Context and Problem Statement

The current NAS runs TrueNAS on the tank host at 192.168.100.2. The user does not use TrueNAS
features. The TrueNAS UI adds attack surface and a mutable OS state. The user wants a hardened,
immutable platform with less UI surface. The host also serves NFS shares for the utility cluster.
Four PersistentVolumes of the `nfs-truenas` StorageClass mount `/mnt/tank/csi` from this host.

The migration target is a NixOS host named `nas`. The name carries no myth and no OS claim.
Design facts and the install runbook live in the skill `nixos-zfs-nas`. Disk facts live in the
repo `home-ops-inventory`.

## Decision

Replace TrueNAS with NixOS on the same hardware. Build one ZFS pool named `tank`.

1. Data pool: one raidz2 vdev of four WD Red Plus WD80EFPX 8 TB drives. All four drives are CMR.
   The pool gives about 14.5 TiB usable space.
2. No special vdev. The host has no controller-independent USB port pair. A special vdev over USB
   would put pool metadata on a flaky transport.
3. Boot disk: the WD Black SN720 256 GB NVMe (serial 175015423704). It carries the root
   filesystem and a SLOG dataset of about 20 GB.
4. Docker data-root: undecided. The preferred option is a separate SATA disk with its own ZFS
   pool. The fallback option is a `tank/docker` dataset on the raidz2 pool. The lane is mostly
   ephemeral infrastructure, so either option is acceptable.
5. CSI storage: drop the four `nfs-truenas` PVs. All four are recreatable. After cutover, the PVs
   mount fresh empty directories under `/mnt/tank/csi`.
6. Old TrueNAS data: keep the old `tank` pool as the only second copy of the keep-set until we
   restore and scrub the new pool. The bifrost vault is not real yet. `external1` is the only
   other copy until a verified send/recv and a test restore.

## Gates before the wipe

The wipe is the irreversible step. It waits for these gates.

1. Memory test: the new Crucial 32 GB DIMM passed all tests. This gate is green by user report.
2. Keep-set verdict: the `ext1-verify` job runs a full decrypt-read pass. The verdict arrives
   between 01:30 and 03:30. The wipe waits for this verdict.
3. UPS and feed separation: the NAS and its power feed must be separated before cutover.

The gate order never changes: verdict, then pool rebuild, then dataset restore, then exports,
then consumer reattach.

## Consequences

- The NAS runs an immutable NixOS config. The TrueNAS UI disappears. Hardening improves.
- The pool is plain raidz2. It tolerates two drive failures. It has no special vdev.
- Docker data stays isolated from the pool if the separate disk option wins.
- The CSI PVs refill from empty after cutover. Harbor is a pull-through cache. Trivy and
  jobservice data are ephemeral. The pocket-id primary lives elsewhere.
- The old pool stays intact until the new pool passes restore and scrub. Only then does the old
  pool lose its second-copy role.
- If the bifrost vault never lands, `external1` remains the only off-host copy. A verified
  send/recv and test restore must close that gap.

## References

- Skill `nixos-zfs-nas`: design facts and install runbook.
- Repo `home-ops-inventory`: disk entries for the four spinners and the NVMe.
- ADR 0026: NixOS as the docker-lane platform (bifrostix pilot).
