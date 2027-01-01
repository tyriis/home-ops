# Pool Rebuild Runbook

This runbook rebuilds the `tank` and `fast` pools and reinstalls the `nas` host from the NixOS live
ISO. The pool creation commands and dataset properties come from the `nixos/hosts/nas.nix` header
comments. Steps marked **UNVERIFIED** are reconstructed from the 2026-12-20 installer session
notes, not quoted from a saved runbook.

Do not run `zpool import -s` or any scan import on this host. Pool operations are installer-time work, and NixOS never creates pools.

## 1. Boot the NixOS live ISO

Boot the host from the NixOS live ISO. **UNVERIFIED:** the exact ISO build and boot menu steps are reconstructed.

Confirm the live session has `zpool`, `zfs`, and `nix` available:

```sh
zpool version
nix --version
```

## 2. Identify and wipe the target disks

List the stable by-id paths and match the serials. The four data drives are WD Red Plus WD80EFPX
8 TB with serials `WD-RD3EAR9G`, `WD-RD3Y2ETG`, `WD-RD38RVAG`, and `WD-RD396U0G`. The SLOG target
is partition 2 of the boot NVMe `nvme-WDC_WDS256G1X0C-00ENX0_175015423704`. The fast target is
`ata-Samsung_SSD_870_EVO_500GB_S6PYNL0TB36798Y`.

**UNVERIFIED:** the exact wipe command order below is reconstructed. Confirm every by-id path before you run it. Never wipe boot NVMe p1 (efi) or p3 (root) during a pool-only rebuild.

```sh
ls -l /dev/disk/by-id/
wipefs -a /dev/disk/by-id/<WD80EFPX-by-id-WD-RD3EAR9G>
wipefs -a /dev/disk/by-id/<WD80EFPX-by-id-WD-RD3Y2ETG>
wipefs -a /dev/disk/by-id/<WD80EFPX-by-id-WD-RD38RVAG>
wipefs -a /dev/disk/by-id/<WD80EFPX-by-id-WD-RD396U0G>
wipefs -a /dev/disk/by-id/nvme-WDC_WDS256G1X0C-00ENX0_175015423704-part2
wipefs -a /dev/disk/by-id/ata-Samsung_SSD_870_EVO_500GB_S6PYNL0TB36798Y
```

## 3. Create the tank pool

Create `tank` as one raidz2 vdev of the four HDDs plus the 20G SLOG partition on boot NVMe p2. These flags and the vdev layout come from `nixos/hosts/nas.nix`.

```sh
zpool create -o ashift=12 -o autotrim=on tank \
  raidz2 \
  /dev/disk/by-id/<WD80EFPX-by-id-WD-RD3EAR9G> \
  /dev/disk/by-id/<WD80EFPX-by-id-WD-RD3Y2ETG> \
  /dev/disk/by-id/<WD80EFPX-by-id-WD-RD38RVAG> \
  /dev/disk/by-id/<WD80EFPX-by-id-WD-RD396U0G> \
  log /dev/disk/by-id/nvme-WDC_WDS256G1X0C-00ENX0_175015423704-part2
zfs set mountpoint=/mnt/tank tank
```

**UNVERIFIED:** the `zfs set mountpoint=/mnt/tank tank` line is reconstructed. `nas.nix` states only that the mountpoints live under `/mnt/tank`.

Reject a special vdev for this chassis. The chassis has no controller-independent USB port pair, so a special vdev would share a controller and cable with pool metadata.

## 4. Create the fast pool

Create `fast` on the Samsung 870 EVO 500 GB. The command comes from `nixos/hosts/nas.nix`.

```sh
zpool create -o ashift=12 -o autotrim=on fast \
  /dev/disk/by-id/ata-Samsung_SSD_870_EVO_500GB_S6PYNL0TB36798Y
zfs set mountpoint=/mnt/fast fast
```

**UNVERIFIED:** the `zfs set mountpoint=/mnt/fast fast` line is reconstructed.

## 5. Create the datasets

Create unique passphrases for every dataset from the escrow, and write them to the keyfiles with
mode 0600 under mode 0700 directories. The escrow is `dataset-keys.json` plus the vault passphrase
in the password manager and the printed copy held by tyriis. Do not reuse one key. Do not recreate
the retired `tank/csi` orphan.

```sh
install -d -m 0700 /var/lib/zfs-keys/tank /var/lib/zfs-keys/fast
install -m 0600 /dev/null /var/lib/zfs-keys/tank/media.key
# Repeat for each key with the unique passphrase from escrow:
# fast/csi fast/docker tank/fotos tank/home tank/immich tank/media tank/minio tank/public tank/syncthing
zfs create -o atime=off -o xattr=sa -o recordsize=1M -o compression=lz4 \
  -o encryption=aes-256-gcm -o keyformat=passphrase \
  -o keylocation=file:///var/lib/zfs-keys/tank/media.key tank/media
```

**UNVERIFIED:** the keyfile setup commands are reconstructed from the `nas.nix` property rules.

Apply these per-dataset properties from the `nas.nix` dataset table. Each dataset uses its own keyfile path under `/var/lib/zfs-keys/<pool>/<dataset>.key`.

| Dataset          | recordsize | compression | Extra properties                      |
| ---------------- | ---------- | ----------- | ------------------------------------- |
| `tank/media`     | 1M         | lz4         | `atime=off xattr=sa`                  |
| `tank/immich`    | 1M         | lz4         | `atime=off xattr=sa`                  |
| `tank/fotos`     | 1M         | lz4         | `atime=off xattr=sa`                  |
| `tank/minio`     | 1M         | zstd        | `atime=off xattr=sa acltype=posixacl` |
| `tank/home`      | 128K       | lz4         | `atime=off xattr=sa`                  |
| `tank/public`    | 128K       | lz4         | `atime=off xattr=sa`                  |
| `tank/syncthing` | 128K       | lz4         | `atime=off xattr=sa`                  |
| `fast/docker`    | 128K       | zstd        | `atime=off xattr=sa`                  |
| `fast/csi`       | 128K       | zstd        | `atime=off xattr=sa acltype=posixacl` |

```sh
zfs create -o atime=off -o xattr=sa -o recordsize=1M -o compression=zstd \
  -o acltype=posixacl -o encryption=aes-256-gcm -o keyformat=passphrase \
  -o keylocation=file:///var/lib/zfs-keys/tank/minio.key tank/minio
zfs create -o atime=off -o xattr=sa -o recordsize=128K -o compression=zstd \
  -o encryption=aes-256-gcm -o keyformat=passphrase \
  -o keylocation=file:///var/lib/zfs-keys/fast/docker.key fast/docker
zfs create -o atime=off -o xattr=sa -o recordsize=128K -o compression=zstd \
  -o acltype=posixacl -o encryption=aes-256-gcm -o keyformat=passphrase \
  -o keylocation=file:///var/lib/zfs-keys/fast/csi.key fast/csi
```

Skip `tank/csi`. It is a retired 2026-12-21 orphan, and nothing consumes it.

## 6. Set the hostId

`nixos/hosts/nas.nix` declares `networking.hostId = "a2939797"`. Keep this value for pool reservations. Do not edit it during a rebuild of the same host.

## 7. Install NixOS

Install the host from the flake. **UNVERIFIED:** the exact source path and target mount steps are reconstructed.

```sh
nixos-install --flake .#nas
```

## 8. Run the first-boot probes

Run the post-boot probes after the first boot. `zfs-data-import` must import the pools from cache, load keys, and mount datasets before Docker and knfsd start.

```sh
systemctl status zfs-data-import
zpool status
exportfs -v
docker info --format '{{.DockerRootDir}}'
```

Expect `zfs-data-import` active and successful, `tank` and `fast` ONLINE, 7 exports with fsid 1-6 and 8 only, and `/mnt/fast/docker` as the Docker data-root.

## 9. Restore the doco-cd bootstrap

The doco-cd bootstrap container is Arcane-managed (ADR 0024). Host bootstrap files live at
`/opt/doco-cd/compose.yaml`, `/etc/doco-cd/nas.env` (`TARGET=nas`), `/etc/doco-cd/age-keys.txt`
(0600), and `/etc/doco-cd/webhook_secret` (0600). The compose default reads the age key at
`/run/secrets/sops_age_key`. Do not set `SOPS_AGE_KEY_FILE`.

Recover the age key from the control copy `~/.config/doco-cd/nas/age-keys.txt` on jarvis. Copy it
to `/etc/doco-cd/age-keys.txt` on `nas` and keep mode 0600. **UNVERIFIED:** the transfer command,
the webhook secret restore, and the Arcane project re-point steps are reconstructed. In Arcane,
point the `nas` doco-cd project at `/opt/doco-cd/compose.yaml`.

## 10. Rebuild from the seeded tree

The live rebuild command on the host is:

```sh
ssh root@nas.techtales.io "cd /root/nixos && nixos-rebuild switch --flake '.#nas' && systemctl restart docker && exportfs -ra"
```

`/root/nixos` is a seeded copy of this repository's `nixos/` tree, not a git checkout.
