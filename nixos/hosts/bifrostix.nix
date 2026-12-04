# bifrostix — NUC7i5 docker-lane pilot host (#11792).
{
  imports = [ ./hardware-bifrostix.nix ./bifrostix-fs.nix ];

  networking.hostName = "bifrostix";

  # Subnet-router role for the tailscale node (docker/bifrostix/tailscale):
  # advertised subnets only forward while these are set; the verify-suite
  # audits them. src_valid_mark makes rp_filter trust tailscale's fwmark on
  # marked connections (tailscaled's router check warns while it is 0).
  boot.kernel.sysctl."net.ipv4.ip_forward" = "1";
  boot.kernel.sysctl."net.ipv4.conf.all.src_valid_mark" = "1";
  boot.kernel.sysctl."net.ipv6.conf.all.forwarding" = "1";

  # Addressing: DHCP, no host-static block. The gateway holds a static
  # reservation for this NIC — controller entry "bifrostix", network
  # WORKSTATIONS (VLAN 30), fixed 192.168.30.31 (unifi
  # feat(clients): add bifrostix to workstations, 2026-11-16).
  # One addressing source per link, and it is the network: a
  # host-static beside a lease makes the static unreachable (kernel
  # replies to static-address probes from the lease source — proven
  # live 2026-11-16 with .180 and .231 on one NIC).
  #
  # Superseded the same day: host-static .180 + DHCP hybrid
  # (#11965/#11966, the dual-address defect) and pure host-static
  # (#11967) — the reservation is the address guarantee, held by the
  # controller where the fleet's addressing lives.

  # Name the NIC by MAC so the name survives kernel/driver changes
  # without a hand-written .link on the host. Predictable naming alone
  # would name the NIC enp0s31f6 (e1000e on NUC7).
  systemd.network.links."10-eno1-name" = {
    matchConfig.MACAddress = "94:c6:91:19:a5:16";
    linkConfig.Name = "eno1";
  };

  # The initrd SSH escape lane (docker-lane baseline) needs the NIC
  # driver present in stage 1 — initrd networking does not pull it in,
  # and without it there is no link, no DHCP, no port 2222. Proven the
  # hard way by the drill on 2026-11-16. Phase C LUKS unlock needs the
  # same module for the same reason.
  boot.initrd.kernelModules = [ "e1000e" ];

  system.stateVersion = "26.05";
}
