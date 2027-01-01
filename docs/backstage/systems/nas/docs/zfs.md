# ZFS

The `nas` host runs OpenZFS on NixOS. Two pools exist: `tank` on the four HDDs and `fast` on the USB SSD. Every dataset uses native encryption with a unique keyfile.

## Pools

| Pool   | Vdev             | Devices                                                                                                      | State  |
| ------ | ---------------- | ------------------------------------------------------------------------------------------------------------ | ------ |
| `tank` | `raidz2` + `log` | Four WD Red Plus WD80EFPX 8 TB drives (`WD-RD3EAR9G`, `WD-RD3Y2ETG`, `WD-RD38RVAG`, `WD-RD396U0G`) plus SLOG | ONLINE |
| `fast` | single disk      | Samsung 870 EVO 500 GB (`S6PYNL0TB36798Y`) on a USB bridge                                                   | ONLINE |

The boot NVMe is a WD Black SN720 256G with serial `175015423704`. It has three partitions: p1
is a 512M efi vfat partition, p2 is a 20G raw SLOG partition (`PARTLABEL slog`), and p3 is the
btrfs root. The stable by-id paths are `nvme-WDC_WDS256G1X0C-00ENX0_175015423704` for the boot
disk (p2 is the SLOG) and `ata-Samsung_SSD_870_EVO_500GB_S6PYNL0TB36798Y` for the fast disk.

## Datasets

The dataset table comes from the comments in `nixos/hosts/nas.nix`.

| Dataset          | recordsize | compression | Purpose                                                                |
| ---------------- | ---------- | ----------- | ---------------------------------------------------------------------- |
| `tank/media`     | 1M         | lz4         | Video library (jellyfin/plex)                                          |
| `tank/immich`    | 1M         | lz4         | Immich originals (Immich server is not here)                           |
| `tank/fotos`     | 1M         | lz4         | Family photo archive                                                   |
| `tank/minio`     | 1M         | zstd        | silo S3 objects (via Docker)                                           |
| `tank/home`      | 128K       | lz4         | CSI-style volume data                                                  |
| `tank/public`    | 128K       | lz4         | Public data                                                            |
| `tank/syncthing` | 128K       | lz4         | Syncthing data                                                         |
| `tank/csi`       | 128K       | lz4         | Retired 2026-12-21: export gone, empty orphan, safe to destroy anytime |
| `fast/docker`    | 128K       | zstd        | Docker data-root, excluded from snapshots                              |
| `fast/csi`       | 128K       | zstd        | NFS PV target, exported as fsid=8                                      |

Pool-wide properties are `atime=off` and `xattr=sa` at create time. `acltype=posixacl` applies to
`csi` and `minio` for Harbor ACL semantics. The `tank` mountpoints live under `/mnt/tank`.
`fast/docker` hosts the Docker data-root at `/mnt/fast/docker`. `fast/csi` is exported over NFS
and backed by the `fast` pool.

## Encryption and keys

Every dataset uses `encryption=aes-256-gcm` and `keyformat=passphrase` with a unique per-dataset
passphrase. The key location is `keylocation=file:///var/lib/zfs-keys/<pool>/<dataset>.key`. Ten
keyfiles exist: `fast/{csi,docker}` and
`tank/{csi,fotos,home,immich,media,minio,public,syncthing}`. Keyfiles are mode 0600, and the key
directories are mode 0700.

The passphrase escrow is `dataset-keys.json` plus the vault passphrase. It lives in the password
manager and in a printed copy held by tyriis. Encryption protects against pool-only theft, not a
stolen chassis. Off-box copies remain the real boundary.

## Stage-2 import

The initrd cannot read keyfiles under `/var/lib/zfs-keys`. The custom `zfs-data-import` stage-2
unit imports cache-listed pools after `local-fs.target` and before Docker and knfsd. The unit
runs `zpool import -c /etc/zfs/zpool.cache -a || true`, then `zfs load-key -a || true`, then
`zfs mount -a`. Import from the cache only. Never use `zpool import -s` or any scan import,
because a vault disk such as `external1` must never enter this path. The unit is required by
`docker.service` and `nfs-server.service`, and the NFS exports republish after the datasets mount.

## ARC and scrub

The host sets `zfs.zfs_arc_max=25769803776` (24 GiB) and `zfs.zfs_arc_min=4294967296` (4 GiB). `services.zfs.autoScrub` runs weekly on the `tank` pool only. The USB `fast` pool is not scrubbed. `boot.zfs.forceImportRoot` stays `false`.

## Disaster recovery

Use the passphrase escrow and the cache-only import path. Do not scan for pools.

```sh
install -d -m 0700 /var/lib/zfs-keys/tank /var/lib/zfs-keys/fast
# Restore each keyfile from escrow with mode 0600:
install -m 0600 -t /var/lib/zfs-keys/tank /path/to/escrow/tank-media.key
zpool import -c /etc/zfs/zpool.cache -a
zfs load-key -a
zfs mount -a
exportfs -ra
```

## History

The predecessor deployment ran Talos on `nas01`/`nas02` with the ZFS extension and a mirrored pool. See [Installation](installation.md) for that historical material. The current host uses NixOS and the pool layout above.
