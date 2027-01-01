# System: nas

The `nas` system is a dedicated NixOS storage host. The host is an AOOSTAR WTR Pro with an Intel N100 and 32 GiB RAM. It has a 250 GB NVMe boot disk and a 4× 8 TB HDD data pool. A 500 GB SATA SSD on a USB bridge forms the second pool.

## What it provides

- **NFS shares** served to the Kubernetes clusters and consumed via the `csi-driver-nfs` CSI
  driver. The single CSI lane is `fast/csi`, exported under the NFSv4 pseudo-root at
  `nas.techtales.io`.
- **ZFS storage** with a `tank` pool in raidz2 over four 8 TB drives and AES-256-GCM encryption
  with a unique key per dataset. A separate `fast` pool on a 500 GB SSD (USB bridge) holds the
  Docker data-root and the CSI volumes.
- **MinIO S3 endpoint** on the shared `pgsty/silo` image, run as a doco-cd compose stack in
  `docker/nas/minio/`. VolSync uses it as a replication target. See the `minio-nas` component.
- **TLS** for `minio.techtales.io` and `s3.techtales.io` terminated by Traefik
  (`docker/nas/traefik`) with a wildcard certificate for `*.techtales.io` from the Cloudflare DNS
  challenge. No router serves `nas.techtales.io`, and the host has no storage GUI.
- **doco-cd workloads** deployed from this repository as 7 registered stacks: `traefik`,
  `victoria-logs-collector`, `node-exporter`, `zfs-exporter`, `vmagent`, `minio`, and
  `arcane-agent`. The shared `node-exporter` stack carries two services: `node-exporter` and
  `smartctl-exporter`.
- **doco-cd bootstrap container** — Arcane owns its container lifecycle (ADR 0024), and doco-cd
  never deploys itself. The image is digest-pinned, healthy, and polls about every 3 minutes.
  Host bootstrap files are `/opt/doco-cd/compose.yaml`, `/etc/doco-cd/nas.env` (`TARGET=nas`),
  `/etc/doco-cd/age-keys.txt` (0600), and `/etc/doco-cd/webhook_secret` (0600). The container
  reads the age key at the compose default `/run/secrets/sops_age_key`, with no
  `SOPS_AGE_KEY_FILE` override.

## Hardening

- nftables provides a default-deny input chain with exactly one `policy drop`, on `input` only.
  The `forward` and `output` chains accept. Fixed NFS ports let the ruleset admit port 2049 from
  `192.168.100.0/24` only. The Docker hairpin rule admits `443`, `9000`, and `9001` from the
  Docker bridge range.
- The shared sysctl baseline lives in `nixos/modules/hardening.nix`. The host adds
  `zfs.zfs_arc_max` (24 GiB), `zfs.zfs_arc_min` (4 GiB), and
  `sunrpc.tcp_max_slot_table_entries=128`.
- `harden-verify.timer` runs every 10 minutes and starts 300 seconds after boot. The service
  pushes `harden_check_ok{host="nas",check="<name>"}` and `harden_last_run_unix{host="nas"}` to
  the local vmagent import endpoint at `127.0.0.1:8429`.
- Tailscale is absent by design on this host. Exit-node and subnet-router duty lives on bifrost,
  so `services.hardenVerify.tailscale.enable` stays unset here.
- Before the module fix in this change lands on the host, two per-host baseline exceptions stay
  RED in the running verify-suite. These are the `ports_allow` expected set (SSH, NFS 2049, and
  the published S3 ports) and the `sysctl_zfs_zfs_arc_max` / `sysctl_zfs_zfs_arc_min`
  expectations. The rebuild below applies the fix.
- Rebuild the host from the seeded tree with
  `ssh root@nas.techtales.io "cd /root/nixos && nixos-rebuild switch --flake '.#nas' && systemctl restart docker && exportfs -ra"`.

## Verify live state

Verify the live state instead of trusting this page. All probes run over SSH as root, except the
central store queries. The central store queries run against the VictoriaMetrics store.

The hardening gauge queries use the 30-minute range form. The suite pushes every 10 minutes, and
the VictoriaMetrics instant-query lookback is 5 minutes.

| Probe             | Command                                                               | Expect                                           |
| ----------------- | --------------------------------------------------------------------- | ------------------------------------------------ |
| Pools             | `zpool list`                                                          | `tank` and `fast` present, both `ONLINE`         |
| Exports           | `exportfs -v`                                                         | 7 exports: fsid 1-6 and 8 only, no 7, LAN-scoped |
| Containers        | `docker ps --format '{{.Names}} {{.Status}}'`                         | 9 containers, `doco-cd` healthy                  |
| Docker data-root  | `docker info --format '{{.DockerRootDir}}'`                           | `/mnt/fast/docker`                               |
| Console URL       | `curl -sk -o /dev/null -w '%{http_code}' https://minio.techtales.io/` | `200`                                            |
| S3 API URL        | `curl -sk -o /dev/null -w '%{http_code}' https://s3.techtales.io/`    | `403` (auth enforced)                            |
| Host URL          | `curl -sk -o /dev/null -w '%{http_code}' https://nas.techtales.io/`   | `404` (no router)                                |
| Central metrics   | `up{host="nas"}`                                                      | 7 jobs at value `1` (list below)                 |
| Harden probes     | `max_over_time(harden_check_ok{host="nas"}[30m])`                     | All series `1`                                   |
| Harden freshness  | `max_over_time(harden_last_run_unix{host="nas"}[30m])`                | Fresh timestamp                                  |
| Deployer logs     | `docker logs doco-cd --since 2h`                                      | Zero `error` or `fatal` lines                    |
| Seed matches repo | On jarvis: `git archive origin/main nixos`                            | 3 files match `/root/nixos` md5 (list below)     |

The 7 central metric jobs are `node-exporter`, `smartctl-exporter`, `zfs-exporter`, `minio`,
`doco-cd`, `vlagent`, and `vmagent`. The seed md5 comparison covers `hosts/nas.nix`,
`hosts/hardware-nas.nix`, and `flake.lock`.

## Documentation

- [Installation](installation.md) — NixOS install: network prerequisites, boot disk layout, flake install, first-boot probes.
- [NFS Server](nfs-server.md) — the knfsd export contract and consumer rules.
- [ZFS](zfs.md) — ZFS pool layout, encryption, and disaster recovery.
- [CSI lane benchmark](csi-bench.md) — fio numbers for the `nfs-nas` class and the rules they set.
- [Pool Rebuild Runbook](pool-rebuild.md) — pool creation and reinstall steps for a fresh host.
