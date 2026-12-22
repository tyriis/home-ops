# System: nas

The `nas` system is a dedicated NixOS storage host. The host is an AOOSTAR WTR Pro with an Intel N100 and 32 GB RAM. It has a 250 GB NVMe boot disk and a 4× 8 TB HDD data pool.

## What it provides

- **NFS shares** served to the Kubernetes clusters and consumed via the `csi-driver-nfs` CSI driver. The single CSI lane is `fast/csi`, exported under the NFSv4 pseudo-root at `nas.techtales.io`.
- **ZFS storage** with a `tank` pool in raidz2 over four 8 TB drives and AES-256-GCM encryption with a unique key per dataset. A separate `fast` pool on a 500 GB SSD (USB bridge) holds the Docker data-root and the CSI volumes.
- **MinIO S3 endpoint** on the shared `pgsty/silo` image, run as a doco-cd compose stack in `docker/nas/minio/`. VolSync uses it as a replication target.
- **TLS** for `minio.techtales.io` and `s3.techtales.io` terminated by Traefik (`docker/nas/traefik`)
  with a wildcard certificate for `*.techtales.io` from the Cloudflare DNS challenge. No router
  serves `nas.techtales.io`, and the host has no storage GUI.
- **doco-cd workloads** deployed from this repository: `traefik`, `victoria-logs-collector`, `node-exporter`, `vmagent`, `minio` and `arcane-agent`.

## Documentation

- [Installation](installation.md) — historical install notes from the predecessor `nas01`/`nas02` deployment.
- [NFS Server](nfs-server.md) — preparing the disk and exporting NFS shares.
- [CSI lane benchmark](csi-bench.md) — fio numbers for the `nfs-nas` class and the rules they set.
- [ZFS](zfs.md) — ZFS pool setup, encryption, and disaster recovery.
