# nas — Aoostar WTR Pro (Intel N100, 32 GB Crucial DIMM memtest-green
# 2026-12-19, 4x WD Red Plus WD80EFPX, boot NVMe WD Black 256G).
# Successor of the retired TrueNAS box. Pure storage lane: ZFS + knfsd +
# silo S3 under doco-cd. Immich SERVER stays on the main cluster.
#
# DECISION 2026-12-20: TrueNAS donor boot ABANDONED. No final config save,
# no scrub of the old pool — the keep-set certification ('keep-set
# full-read clean, 2026-12-20', external1 disk) stands as the sole gate
# destroying tank. Old pool + boot-pool are simply overwritten.
# MINIMAL BY DECISION: no impermanence on this host (bifrost's
# bifrost-fs.nix is NOT mirrored) — plain btrfs root. Required surface:
# ZFS + knfsd + docker host via the shared docker-lane + hardening
# modules; root SSH with the jarvis TPM key comes from docker-lane
# (login parity with bifrost, port 22 + initrd escape on 2222).
#
# INVARIANTS (zero-change contract with cluster consumers):
#   - hostname/IP: nas.techtales.io / 192.168.100.2 (UniFi reservation)
#   - pool name "tank", mountpoint /mnt/tank — exports keep /mnt/tank/...
#   - dataset ownership must MATCH the consuming pod's uid/gid (all
#     cluster apps run 1000:1000; NFS sec=sys passes numeric ids
#     through and kubelet fsGroup does not apply to inline NFS
#     volumes). "As restored" is NOT an invariant: rsync/zfs recv
#     preserve source-era owners (TrueNAS syncthing ran 3001:3001),
#     which broke the syncthing pod's initial scan on 2026-12-21
#     (permission denied on .stignore/.stfolder; fixed by
#     chown -R 1000:1000 /mnt/tank/syncthing). After any restore
#     from a TrueNAS-era backup, re-chown writable datasets to the
#     consumer uid/gid before reattaching.
#
# POOL CREATION is installer-time, NOT declarative (NixOS imports, never
# creates). Run from the NixOS live ISO (runbook: docs/backstage/systems/
# nas/docs/pool-rebuild.md; exact by-id paths verified 2026-12-19 there):
#
#   zpool create -o ashift=12 -o autotrim=on tank \
#     raidz2 <4x WD80EFPX by-id> log <boot-nvme-slog-part>
#   then per-dataset: atime=off xattr=sa acltype=posixacl(csi,minio)
#                     compression=lz4|zstd recordsize=1M|128K
#                     ENCRYPTED (2026-12-20): every dataset carries
#                     encryption=aes-256-gcm keyformat=passphrase with a
#                     UNIQUE per-dataset key (TrueNAS-parity scheme, user
#                     decision 2026-12-20): keylocation=file:///var/lib/
#                     zfs-keys/<pool>/<dataset>.key (0600, dirs 0700).
#                     Protects pool-only theft, NOT a stolen chassis —
#                     off-box copies stay the real boundary. Passphrase
#                     escrow (dataset-keys.json + vault passphrase) lives
#                     in the password manager + printed copy, held by tyriis.
#
#   zpool create -o ashift=12 -o autotrim=on fast \
#     /dev/disk/by-id/ata-Samsung_SSD_870_EVO_500GB_S6PYNL0TB36798Y
#   datasets: fast/docker (128K, zstd — docker data-root, EXCLUDE from
#   snapshots), fast/csi (128K, zstd, acltype=posixacl — NFS PV target,
#   exported fsid=8). Scrub list stays tank-only (services.zfs.autoScrub).
#
# SPECIAL VDEV: REJECTED for this chassis (2026-12-19 field decision) —
# no controller-independent USB port pair exists, and a special vdev that
# shares both members with one controller/one cable is a pool-killer
# wearing a seatbelt. Plain raidz2 + SLOG is the design. Do not revisit
# unless the special pair lands on genuinely independent controllers.
#   SLOG = 20G partition on the boot NVMe (accepted: boot+SLOG coupling is
#   cheap — OS is a declarative rebuild, worst case a few sync txgs;
#   boot+special would have been forbidden).
{ pkgs, ... }:
{
  imports = [ ./hardware-nas.nix ];

  networking.hostName = "nas";
  networking.useNetworkd = true;
  # Kill the injected 99-ethernet-default-dhcp (eval-proven present; at
  # priority 99 it would outrank per-link units and DHCP both NICs). With
  # useDHCP=false ONLY the two explicit units below exist.
  networking.useDHCP = false;

  # ---------------------------------------------------------------- network
  # LACP bond (user decision 2026-12-20): two Intel I226-V enp2s0/enp3s0
  # (c8:ff:bf:00:ef:da / …ef:db, hardware-verified) into bond0, mode
  # 802.3ad. PREREQUISITE: both UniFi switch ports set to the SAME LACP
  # port profile BEFORE first boot — 802.3ad against unconfigured ports
  # means NO carrier, and there is no LACP fallback in networkd.
  # bond0 MAC = lowest slave MAC = …ef:da => UniFi reservation .2 follows.
  # Hash policy left at networkd default; revisit layer3+4 once real
  # multi-client load says the default hashes badly.
  # ONE kernelModules assignment for the whole host (duplicate attrset
  # fields are a syntax error in a single module file): bonding for the
  # LACP below, zfs for the pool.
  boot.kernelModules = [ "bonding" "zfs" ];
  systemd.network.netdevs."10-bond0" = {
    netdevConfig = { Name = "bond0"; Kind = "bond"; };
    bondConfig = {
      Mode = "802.3ad";
      MIIMonitorSec = "100ms";
      LACPTransmitRate = "fast";
    };
  };
  systemd.network.networks."40-slave-enp2s0" = {
    matchConfig.Name = "enp2s0";
    networkConfig.Bond = "bond0";
  };
  systemd.network.networks."40-slave-enp3s0" = {
    matchConfig.Name = "enp3s0";
    networkConfig.Bond = "bond0";
  };
  systemd.network.networks."40-bond0" = {
    matchConfig.Name = "bond0";
    # Pin the bond MAC to the lowest slave's hardware address. Without
    # this, systemd-networkd assigns a random locally-administered MAC
    # (observed 2026-12-20 first boot: a2:fe:70:..., lease landed on .94)
    # and the UniFi reservation on …ef:da cannot follow the bond.
    linkConfig.MACAddress = "c8:ff:bf:00:ef:da";
    networkConfig.DHCP = "ipv4";
  };

  # Initrd SSH escape lane (docker-lane, port 2222) is blind without the
  # NIC driver in stage 1 — bifrostix proved it (e1000e). VERIFIED ON
  # HARDWARE 2026-12-20: both NICs are Intel I226-V [8086:125c] rev 04,
  # driver igc (lspci + ethtool from the ISO session). The initrd reuses
  # the system .network units, so escape-lane ssh lands on bond0 — the
  # bonding module must be in stage 1 too, or stage-1 has no link.
  boot.initrd.kernelModules = [ "igc" "bonding" ];

  # ---------------------------------------------------------------- ZFS core
  boot.supportedFilesystems = [ "zfs" ];
  # Never force-import a root pool at boot: the pool identity on this host
  # is known and singular; force-import is the flag that let a foreign
  # TrueNAS state surprise us once already (2026-12 pool saga).
  boot.zfs.forceImportRoot = false;
  # NixOS imports pools in the initrd, which cannot read the on-disk
  # keyfiles at /var/lib/zfs-keys — so encrypted data pools sit
  # unimported after every reboot unless stage-2 does it (learned the
  # hard way 2026-12-20: two silent no-import boots). Import from the
  # cache ONLY (never scan: scan-import would mount foreign disks RW —
  # the vault external1 must never enter this path), load the per-
  # dataset keys, mount, and republish NFS exports. Ordered before
  # docker (data-root lives on fast) and knfsd (exports under tank).
  systemd.services.zfs-data-import = {
    description = "Import cache-listed ZFS pools, load keys, mount datasets";
    after = [ "local-fs.target" ];
    before = [ "docker.service" "nfs-server.service" "zfs-mount.service" ];
    requiredBy = [ "docker.service" "nfs-server.service" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      # NOTE: the -c script must be quoted as a single systemd token.
      # ''${x} inside a double-quoted Nix string renders LITERAL ''
      # characters; systemd then feeds bash an empty -c string and
      # bare zpool as $0 (usage error, exit 2). Escaped double quotes
      # are the working shape. Keys live on dataset roots (fast/csi,
      # tank/*), never on the pools, so load-key takes -a.
      ExecStart = "${pkgs.bash}/bin/bash -c \"${pkgs.zfs}/bin/zpool import -c /etc/zfs/zpool.cache -a || true; ${pkgs.zfs}/bin/zfs load-key -a || true; ${pkgs.zfs}/bin/zfs mount -a\"";
    };
  };
  # Stable hostId for pool reservations (multi-host safety when the
  # rotation vaults are ever attached to another machine — never at once).
  networking.hostId = "a2939797";   # generated 2026-12-20, urandom
  boot.kernel.sysctl = {
    # ARC ceiling: 32 GiB box, keep ~8 GiB for knfsd + silo + doco-cd + OS.
    # The old box's 22 GiB ARC "pressure" was just ARC doing ARC things.
    "zfs.zfs_arc_max" = 25769803776;               # 24 GiB
    "zfs.zfs_arc_min" = 4294967296;                # 4 GiB floor
    # knfsd threads: enough for jellyfin/immich bursts at 2.5GbE wire speed.
    "sunrpc.tcp_max_slot_table_entries" = "128";
  };
  services.zfs.autoScrub = {
    enable = true;
    pools = [ "tank" ];                             # scrub the spins; the
    interval = "weekly";                            # USB fast pool earns
  };                                                # its keep without scrubs

  # ---------------------------------------------------------------- knfsd
  # In-kernel NFS server belongs to the OS, not doco-cd. Exports replicate
  # the old TrueNAS contract. no_root_squash is REQUIRED for csi-nfs
  # provisioning; sec=sys mirrors the old config (LAN-trusted segment).
  # Fixed ports so hardening.nix nftables accepts only what it names.
  services.nfs.server = {
    enable = true;
    # sync: NFS clients must get committed-to-disk semantics; SLOG exists
    # to make sync cheap. no_subtree_check: dataset renames must not
    # invalidate client filehandles.
    exports = ''
      /mnt/tank/media        192.168.100.0/24(fsid=1,rw,sync,no_subtree_check,sec=sys,no_root_squash)
      /mnt/tank/immich 192.168.100.0/24(fsid=2,rw,sync,no_subtree_check,sec=sys,no_root_squash)
      /mnt/tank/fotos        192.168.100.0/24(fsid=3,rw,sync,no_subtree_check,sec=sys,no_root_squash)
      /mnt/tank/home         192.168.100.0/24(fsid=4,rw,sync,no_subtree_check,sec=sys,no_root_squash)
      /mnt/tank/public       192.168.100.0/24(fsid=5,rw,sync,no_subtree_check,sec=sys,no_root_squash)
      /mnt/tank/syncthing    192.168.100.0/24(fsid=6,rw,sync,no_subtree_check,sec=sys,no_root_squash)
      /mnt/fast/csi          192.168.100.0/24(fsid=8,rw,sync,no_subtree_check,sec=sys,no_root_squash)
    '';
  };
  # fast/csi (fsid=8) on the 870 EVO is the ONLY CSI lane (decided
  # 2026-12-21): both cluster storage classes name nfs-nas and provision
  # under /mnt/fast/csi. The tank/csi export (fsid=7) is retired — all
  # its old PVs were recreatable pull-through cache, re-provisioned
  # empty on the fast lane. fsid numbers stay stable; 7 is not reused.

  # ---------------------------------------------------------------- datasets
  # Declared as data (single source of truth for audits); an idempotent
  # ensure-datasets script creates/matches properties at first boot.
  # name             recordsize  compression  purpose
  # media            1M          lz4          video library (jellyfin/plex)
  # immich           1M          lz4          immich originals (server NOT here)
  # fotos            1M          lz4          family photo archive
  # minio            1M          zstd         silo S3 objects (via docker)
  # home             128K        lz4          csi-style volume data
  # public           128K        lz4
  # syncthing        128K        lz4
  # csi              128K        lz4          retired 2026-12-21 — export
  # gone, empty dataset orphaned on tank; safe to zfs destroy any time
  # (docker data-root moved to the fast pool 2026-12-20; tank/docker gone)
  # pool-wide: atime=off, xattr=sa (set at create); acltype=posixacl on
  # csi + minio (harbor ACL semantics); mountpoint under /mnt/tank.

  # ---------------------------------------------------------------- S3 lane
  # silo (pgsty/silo) runs under doco-cd like every compose workload; the
  # bucket-key / root credentials follow the proven truenas/synology
  # sops.env pattern. Host-side this needs ONLY the minio dataset (above)
  # + data plane: docker data-root on /mnt/fast/docker, published ports
  # 9000/9001 on the LAN. Compose lives in home-ops docker/nas/ with shared
  # docker/deploy/ templates — separate PR so the storage lane can be
  # reviewed apart from the app lane.
  virtualisation.docker = {
    enable = true;
    # data-root on the USB 870 EVO fast pool (2026-12-20 decision: docker
    # volumes + images ride the SSD lane, not raidz2, not the boot disk).
    # docker-lane carries no data-root default, so the daemon would
    # otherwise land on /var/lib/docker on the NVMe root — set explicitly.
    daemon.settings = {
      "data-root" = "/mnt/fast/docker";
    };
  };

  # ---------------------------------------------------------------- misc
  # doco-cd bootstrap container runs on the host (Arcane-managed, ADR-0024)
  # and deploys the 7 registered stacks. smartctl-exporter runs as a service
  # of the node-exporter stack under doco-cd. gatus probes
  # tcp://nas.techtales.io:2049. tailscale stays absent by design
  # (exit-node duty lives on bifrost).
  system.stateVersion = "25.05";   # origin of this host image lineage; revisit at install
}
