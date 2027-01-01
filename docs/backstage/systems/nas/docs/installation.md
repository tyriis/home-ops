# NixOS Installation

`nas` runs NixOS from this repository's flake. `nixos/flake.nix` composes `nixos/modules/docker-lane.nix`,
`nixos/modules/hardening.nix`, `nixos/hosts/nas.nix`, and `nixos/hosts/hardware-nas.nix`.
Storage creation precedes the OS install. The [Pool Rebuild Runbook](pool-rebuild.md) owns the pool and dataset steps.

## Host facts

| Fact                 | Value                                                                                                                                                                |
| -------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Hostname / address   | `nas` / 192.168.100.2. A UniFi reservation follows the bond0 MAC.                                                                                                    |
| Network              | LACP bond0 (802.3ad) over two Intel I226-V NICs. The MAC pins to `c8:ff:bf:00:ef:da`.                                                                                |
| Network prerequisite | Configure both UniFi switch ports with the same LACP port profile before the first boot. `systemd-networkd` has no fallback, and unconfigured ports mean no carrier. |
| Root SSH             | Provided by `docker-lane`. Port 22, plus the initrd escape lane on port 2222. Stage 1 needs the `igc` and `bonding` modules, and the host declares them.             |
| hostId               | `a2939797`. ZFS uses it for pool reservations. Keep the value on the same chassis.                                                                                   |

## Boot disk layout

Boot disk: WD Black SN720 256G, serial `175015423704`.

| Partition | Size    | Filesystem | Purpose                                       |
| --------- | ------- | ---------- | --------------------------------------------- |
| p1        | 512 MiB | vfat       | `/boot` ESP with systemd-boot (fleet pattern) |
| p2        | 20 GiB  | none       | RAW ZFS SLOG member. Never format it.         |
| p3        | rest    | btrfs      | `nasroot` mounted at `/` with `compress=zstd` |

No swap partition. 32 GiB RAM plus zram covers the host.

## Install steps

The declared values (filesystem UUIDs, kernel modules, mounts) live in `nixos/hosts/hardware-nas.nix` and came from the 2026-12-20 installer session. Steps marked **UNVERIFIED** are reconstructed installer mechanics, not quoted notes.

1. Boot the NixOS live ISO. **UNVERIFIED:** the exact ISO build is reconstructed.
2. Create the `tank` and `fast` pools and their datasets first, per the [Pool Rebuild Runbook](pool-rebuild.md). The OS install depends on them because the Docker data-root and the NFS exports live on those pools.
3. Partition the boot NVMe per the table above. Leave p2 RAW.
4. Format p1 as vfat and p3 as btrfs. Mount them at `/mnt/boot` and `/mnt`. **UNVERIFIED:** the mount steps are reconstructed.
5. Check the filesystem UUIDs against `nixos/hosts/hardware-nas.nix` with `blkid`. Update the file and commit the change when a disk is replaced.
6. Install from a checkout of this repository: `nixos-install --flake .#nas`. **UNVERIFIED:** the invocation details are reconstructed.
7. Reboot. Run the first-boot probes from step 8 of the runbook: `zfs-data-import` active, both pools `ONLINE`, `exportfs -v` showing the 7 exports, and the Docker data-root at `/mnt/fast/docker`.
8. Seed the rebuild tree: copy the repository `nixos/` tree to `/root/nixos` on the host. It is a seeded copy, not a git checkout.
9. Restore the doco-cd bootstrap per step 9 of the runbook.

## Rebuild after changes

The doco-cd stacks sync themselves from git. Only the NixOS layer needs a rebuild:

```sh
ssh root@nas.techtales.io "cd /root/nixos && nixos-rebuild switch --flake '.#nas' && systemctl restart docker && exportfs -ra"
```

Compare the seeded tree against the repository before a rebuild. A `nixos-rebuild switch` from the seed only checks the seed, not `origin/main`:

```sh
git -C ~/projects/tyriis/home-ops fetch origin +refs/heads/main:refs/remotes/origin/main
git -C ~/projects/tyriis/home-ops archive origin/main nixos | ssh root@nas.techtales.io "tar -x -C /tmp && diff -r /tmp/nixos /root/nixos && rm -rf /tmp/nixos"
```
