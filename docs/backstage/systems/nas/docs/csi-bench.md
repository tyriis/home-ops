# CSI lane benchmark: nfs-nas

The `nfs-nas` StorageClass serves Kubernetes volumes from the `fast/csi`
dataset on this host. The dataset lives on a Samsung 870 EVO 500 GB SSD behind
a USB bridge. This page records the fio benchmark that measured that lane.

## Why

A USB bridge is a suspect foundation for a CSI write path. The export uses the
`sync` option and the pool has no SLOG device, so every commit waits for the
platter. We measured before we trusted. The question: can the lane carry
Harbor registry traffic?

## Method

- Runner: Job `nfs-nas-fio` in namespace `storage-bench` on the main cluster.
- Image: `xridge/fio:latest` (fio 3.13).
- Volume: PVC `nfs-nas-bench`, 1 Ti claim on class `nfs-nas`, `ReadWriteOnce`.
- The claim size is deliberately large. Each phase bounds the physical
  footprint, so the run used about 44 GiB of real space. This keeps the
  shared `fast` pool safe.
- Engine: direct I/O (`direct=1`). No filesystem cache. Sequential phases use
  bs=1M with 8 jobs and iodepth=8. Random phases use bs=4K.

The manifest lives in `kubernetes/main/tools/storage-bench/` and Flux does not
reconcile it. Apply it manually to re-run:

```sh
kubectl --context admin@main apply -f kubernetes/main/tools/storage-bench/nfs-nas-fio.yaml
kubectl --context admin@main -n storage-bench logs job/nfs-nas-fio -f
kubectl --context admin@main delete ns storage-bench
```

## Results

Run date: 2026-12-22. Wall time: 83 minutes. Errors: none.

| Phase               | Result                | Latency avg | Notes                               |
| ------------------- | --------------------- | ----------- | ----------------------------------- |
| Sequential write 1M | 105 MiB/s             | 75 ms       | max clat 902 ms                     |
| Sequential read 1M  | 256 MiB/s             | 31 ms       | network line rate                   |
| Random write 4K     | 807 IOPS (3.3 MiB/s)  | 9.9 ms      | 8 GiB took 30 min                   |
| Random read 4K      | 16.1k IOPS (63 MiB/s) | 0.5 ms      | the ARC serves most reads           |
| fsync write 4K      | 587 IOPS (2.4 MiB/s)  | 1.7 ms      | psync, iodepth=1, 4 GiB took 30 min |

## Reading

The lane is read-optimized and write-crippled.

Reads perform well. Sequential reads reach the network limit, and random reads
hit 16k IOPS because the ZFS ARC serves hot data. Pull traffic benefits.

Writes perform poorly. Each small commit pays the USB round trip with no SLOG
relief. 600 to 800 IOPS is the write ceiling of this lane. The earlier local
figure of 424 MB/s came from async writes through ZFS and does not survive
the sync NFS semantics.

## Decision

- Harbor registry data stays on `nfs-nas`. A pull-through mirror is
  read-dominant, and reads are the measured strength.
- Write-heavy components belong on local classes instead. Harbor jobservice
  and trivy are the known candidates.
- No new write-heavy PVC may use `nfs-nas` while the SSD hangs off a USB
  bridge. Move the disk to an internal SATA port first. This rule applies to
  Kubernetes PVCs only. The Docker data-root lives on the `fast` pool by the
  2026-12-20 decision.
- The retired `tank/csi` export (fsid=7) must never be reused. New volumes
  land under `/mnt/fast/csi/` on both clusters.
