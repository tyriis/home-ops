# bifrost — NUC 14 Essential docker-lane host (#11420 rebuild, 2026-11-19).
# Carries the SAME 256 GB WD SN720 that proved every boot mechanic as
# bifrostix on the NUC7i5: the disk is the system, the chassis is a
# peripheral. At cutover this host inherits the name, the address, and
# the workloads of the decommissioned Lightwhale bifrost, and bifrostix
# retires as a separate host.
{
  imports = [ ./hardware-bifrost.nix ./bifrost-fs.nix ];

  networking.hostName = "bifrost";

  # SSH door, named guests only: jarvis (fleet admin box, all automation)
  # and red (the user's workstation, for hands-on sessions). Both hold
  # UniFi fixed-lease reservations (192.168.30.100 / .20, use_fixedip
  # verified 2026-12-22). Everything else is dropped before sshd, which
  # also drains the chronic scanner noise from the logs.
  # Recovery if a reservation ever moves: initrd SSH :2222 boots outside
  # this ruleset; edit security.hardening.sshAllowFrom and reboot.
  security.hardening.sshAllowFrom = [ "192.168.30.100" "192.168.30.20" ];

  # LLMNR off: systemd-resolved was answering name-resolution fallbacks on
  # TCP+UDP 5355 at 0.0.0.0. Nothing on this host resolves names through
  # LLMNR (LAN names come from UniFi DNS, tailnet names from tailscaled), so
  # the listener is removed rather than merely tolerated.
  services.resolved.llmnr = "no";

  # Verify-suite reality for this host's listener set. The gateway publishes
  # on loopback (docker/bifrost/new-api/.env) and sparkDash on 127.0.0.1:5555;
  # Traefik keeps the intentional LAN-facing 80/443 (nftables still admits
  # only 22 for new connections). 5355 is absent from both lists: with LLMNR
  # disabled no process may hold it again, and a return flags red.
  services.hardenVerify = {
    publicAllowPorts = [ 22 80 443 ];
    loopbackAllowPorts = [ 8429 9100 9500 9633 9120 8080 53 ];
    # Must match `tailscale debug prefs` AdvertisedRoutes: exit prefixes + LAN subnets.
    tailscale = {
      enable = true;
      advertisedRoutes = [
        "0.0.0.0/0"
        "::/0"
        "192.168.1.0/24"
        "192.168.30.0/24"
        "192.168.100.0/24"
      ];
    };
  };

  # Tailscale subnet-router role: rp_filter must trust tailscaled's fwmark
  # on marked forwarded connections; the router check warns while this is 0.
  boot.kernel.sysctl."net.ipv4.conf.all.src_valid_mark" = "1";

  # Addressing: DHCP, no host-static block. One addressing source per
  # link, and it is the network — proven the hard way as bifrostix with
  # .180/.231 on one NIC (2026-11-16: kernel answers probes for the
  # static address from the lease source; the static is unreachable).
  # Controller entry "bifrost" (48:21:0b:71:f2:40) has a fixed lease
  # at 192.168.100.10; the reservation keys to the host's DUID.

  # MAC-name the NIC — known from first physical boot (2026-12-07).
  systemd.network.links."10-eno1-name" = {
    matchConfig.MACAddress = "48:21:0b:71:f2:40";
    linkConfig.Name = "eno1";
  };

  # The initrd SSH escape lane (docker-lane baseline) needs the NIC
  # driver present in stage 1 — a driverless initrd has no link, no
  # DHCP, no 2222 (bifrostix: e1000e, proven by the 2026-11-16 drill).
  # NUC 14 Essential's 2.5GbE is a Realtek RTL8125D/BG-CG (ASUS spec,
  # verified 2026-11-19) — r8169, not igc: no Intel NIC on this board.
  # Firmware ships: hardware.enableRedistributableFirmware is NixOS-on
  # and linux-firmware carries rtl_nic/rtl8125*.
  boot.initrd.kernelModules = [ "r8169" ];

  # Not 26.11: this host continues the bifrostix disk and inherits its
  # @persistent/var-lib-nixos uid state. stateVersion describes the
  # system's origin, not the chassis.
  system.stateVersion = "26.05";
}
