# hardware-nas — STUB. Regenerate on the target with
#   nixos-generate-config --show-hardware-config > hosts/hardware-nas.nix
# from the first real boot ( installer session ) and commit the output
# before declaring the host buildable. Expect: amd/usb/nvme modules,
# r8169 or equivalent for the two 2.5G NICs (WTR Pro: 2x 2.5GbE — driver
# to be confirmed at first boot, NOT assumed), zfs in initrd is provided
# by boot.supportedFilesystems in nas.nix.
{ ... }:
{
  boot.initrd.availableKernelModules = [ "nvme" "xhci_pci" "ehci_pci" "usb_storage" ];
  boot.initrd.kernelModules = [ ];
  boot.kernelModules = [ "kvm-amd" ];
  boot.extraModulePackages = [ ];

  # Boot disk: WD Black NVMe 256G (existing), GPT:
  #   p1 1G vfat   /boot          (systemd-boot, same fleet pattern)
  #   p2 nix 235G  /              ext4 or btrfs — fleet default btrfs
  #   p3 20G       SLOG partition (zpool add log at create time; left
  #                UNFORMATTED here so zpool owns it entirely)
  # Swap: none — 32 GiB RAM + 24 GiB ARC ceiling; zram instead.
  zramSwap.enable = true;

  fileSystems."/" = {
    device = "REPLACE-UUID-boot-root";             # fill from installer
    fsType = "btrfs";
  };
  fileSystems."/boot" = {
    device = "REPLACE-UUID-boot-esp";
    fsType = "vfat";
  };
}
