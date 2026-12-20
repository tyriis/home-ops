# hardware-nas — Aoostar WTR Pro, filled from the live installer session
# 2026-12-20 (by-id device paths, blkid UUIDs, lspci/ethtool NIC facts —
# both NICs Intel I226-V [8086:125c], driver igc). Layout on the boot NVMe
# (WD Black SN720 256G, serial 175015423704):
#   p1 512M vfat /boot (systemd-boot, fleet pattern)
#   p2 20G   RAW     SLOG partition (zpool log member — never format)
#   p3 rest  btrfs   nasroot = / (compress=zstd)
# No swap partition: 32 GiB RAM + zram (docker-lane).
{ ... }:
{
  boot.initrd.availableKernelModules = [ "nvme" "xhci_pci" "ehci_pci" "usb_storage" ];
  boot.initrd.kernelModules = [ ];
  boot.kernelModules = [ "kvm-amd" ];
  boot.extraModulePackages = [ ];

  # Boot disk: WD Black SN720 256G (serial 175015423704).
  # Swap: none — 32 GiB RAM + 24 GiB ARC ceiling; zram instead.
  zramSwap.enable = true;

  fileSystems."/" = {
    device = "UUID=1cf5c4f6-332f-405a-b58c-505522cb22c1";   # nasroot btrfs
    fsType = "btrfs";
    options = [ "compress=zstd" ];
  };
  fileSystems."/boot" = {
    device = "UUID=FFEE-6B93";                               # ESP
    fsType = "vfat";
  };
}
