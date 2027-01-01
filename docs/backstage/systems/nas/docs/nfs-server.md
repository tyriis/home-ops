# NFS Server

The `nas` host serves NFS with the in-kernel Linux NFS server (`knfsd`). The NFS server is an OS service declared in `nixos/hosts/nas.nix` (`services.nfs.server`). It is not a doco-cd container.

## Exports

The export list is the `services.nfs.server.exports` value in `nixos/hosts/nas.nix`. Live `exportfs -v` output matches this list.

| Path                  | Client           | fsid | Options                                           |
| --------------------- | ---------------- | ---- | ------------------------------------------------- |
| `/mnt/tank/media`     | 192.168.100.0/24 | 1    | `rw,sync,no_subtree_check,sec=sys,no_root_squash` |
| `/mnt/tank/immich`    | 192.168.100.0/24 | 2    | `rw,sync,no_subtree_check,sec=sys,no_root_squash` |
| `/mnt/tank/fotos`     | 192.168.100.0/24 | 3    | `rw,sync,no_subtree_check,sec=sys,no_root_squash` |
| `/mnt/tank/home`      | 192.168.100.0/24 | 4    | `rw,sync,no_subtree_check,sec=sys,no_root_squash` |
| `/mnt/tank/public`    | 192.168.100.0/24 | 5    | `rw,sync,no_subtree_check,sec=sys,no_root_squash` |
| `/mnt/tank/syncthing` | 192.168.100.0/24 | 6    | `rw,sync,no_subtree_check,sec=sys,no_root_squash` |
| `/mnt/fast/csi`       | 192.168.100.0/24 | 8    | `rw,sync,no_subtree_check,sec=sys,no_root_squash` |

## Client and option rules

- The LAN restriction is `192.168.100.0/24` on every export. The host has no public NFS surface.
- `rw` lets cluster consumers write to the dataset.
- `sync` gives clients committed-to-disk semantics. The SLOG device on the boot NVMe makes `sync` cheap.
- `no_subtree_check` keeps client filehandles valid across dataset renames.
- `sec=sys` passes numeric UID and GID values through, which matches the LAN-trusted segment.
- `no_root_squash` is required for `csi-driver-nfs` provisioning.

## fsid allocation

The `tank` exports use fsid 1 to 6. The single CSI lane `/mnt/fast/csi` uses fsid=8. The retired
`tank/csi` export used fsid=7, and fsid=7 must never be reused. `/mnt/tank/csi` is an empty
orphaned dataset, and it is safe to destroy at any time. All old `nfs-nas` PVs were recreatable
pull-through cache, and they now provision empty on the `fast/csi` lane.

## Ports and firewall

The server speaks NFSv4 on TCP port 2049 only. The NFSv3 portmap trio (111, 20048, 32803) stays closed. `nixos/modules/hardening.nix` admits TCP 2049 from `192.168.100.0/24` only. The fixed port keeps the nftables allowlist exact.

## Consumer contract

Dataset ownership must match the consuming pod UID and GID, which is 1000:1000 for cluster apps.
`sec=sys` passes numeric IDs through. The kubelet `fsGroup` does not apply to inline NFS volumes.
A restore from TrueNAS-era backups can preserve old owners (for example, syncthing ran 3001:3001).
Re-chown writable datasets to 1000:1000 after a restore before reattaching them. Example:
`chown -R 1000:1000 /mnt/tank/syncthing`.

## History

The earlier btrfs `/dev/sda` recipe is removed. Git history and [Installation](installation.md) carry the predecessor setup notes.
