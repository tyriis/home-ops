# System: bifrost

The bifrost system is an ASUS NUC 14 Essential mini-server. It runs NixOS as the docker-lane host. Its purpose is to serve as the LLM API gateway (new-api) and the sparkDash host (monitoring for the DGX Sparks).

It operates on the LAN only. Tailscale is not deployed on this host.

> **Successor to bifrostix:** bifrostix (NUC7i5) was the NixOS docker-lane pilot host. It retired in December 2026. bifrost inherits the name, the address, and the workloads.

## Hardware

| Device                | CPU/SoC    | OS    | OS Disk     | Data Disk | RAM   | Purpose |
| --------------------- | ---------- | ----- | ----------- | --------- | ----- | ------- |
| ASUS NUC 14 Essential | Intel N250 | NixOS | 256 GB NVMe | —         | 16 GB | AI-Edge |

## What it hosts

- **new-api** — LLM API gateway ([ai.techtales.io](https://ai.techtales.io), port `3000`).
- **traefik** — LAN reverse proxy on `80`/`443`.
- **sparkDash** — DGX Spark monitoring dashboard (port `8080`).

## Deployment

Deploy via doco-cd from `docker/bifrost/` in this repository. Each service directory holds a thin
compose include shim. The shim pulls the shared service definition from `docker/deploy/<svc>/compose.yaml`.
Host-relative paths (env_file, bind mounts) resolve against the host directory.

## Current state

| Item          | Value                                                                 |
| ------------- | --------------------------------------------------------------------- |
| Hardware      | ASUS NUC 14 Essential (Intel N250), 16 GB RAM, 256 GB NVMe            |
| OS            | NixOS 27.05, flake-built from `nixos/` in this repo                   |
| nixpkgs pin   | `c555305170f8bdcc9d420912c04cdf3d6d61d08c` (flake.lock)               |
| Kernel        | 6.18.x LTS, pinned via `boot.kernelPackages`                          |
| Boot          | systemd-boot, EFI, btrfs root (subvol `@` — impermanence)             |
| Swap          | zram only (no disk swap, no swapfile)                                 |
| Network       | systemd-networkd, fixed lease 192.168.100.10 (UniFi reservation)      |
| Host services | sshd, dockerd, timesyncd, nftables, journald+syslog, auditd, earlyoom |
| Docker        | overlay2 on btrfs, daemon-default json-file 10m x 3                   |
| Firewall      | nftables `inet filter`, input default-deny, SSH throttled 30/min      |
| Hardening     | Phase A of the ADR — applied 2026-11-15, current gen 27               |

## Verify live state

Verify the live state instead of trusting this page. All probes run over SSH as root.

| Check             | Probe                                                                                                    | Expect                                         |
| ----------------- | -------------------------------------------------------------------------------------------------------- | ---------------------------------------------- |
| Firewall live     | Run `nft list ruleset` and count `policy drop` occurrences                                               | 1 — input only. Forward and output stay accept |
| Core services     | `systemctl is-active nftables sshd docker`                                                               | `active` x3                                    |
| Sysctls persisted | `sysctl -n kernel.yama.ptrace_scope kernel.softlockup_panic`                                             | `1` and `1`                                    |
| Docker contract   | `docker info --format '{{.Driver}} {{.LoggingDriver}}'`                                                  | `overlay2 json-file`                           |
| Declarative no-op | Run `cd /root/nixos && nixos-rebuild switch --flake .#bifrost` (on-host checkout; repo path is `nixos/`) | `Done.` with no diff                           |

## NixOS operational notes

- Apply one risky control per rebuild. Gate each rebuild behind a reboot. Every rebuild so far
  self-recovered after a clean reboot (4 gates, ~80 s to back).
- Firewall changes carry a dead-man rollback timer. The timer runs
  `systemd-run --on-active=180s <previous-generation>/bin/switch-to-configuration switch`. Disarm it
  only after you prove fresh SSH sessions work. Note: `systemctl abort` leaves a transient timer
  pending. Stop it explicitly.
- An nftables service restart mid-run flushes Docker's iptables-nft tables. Restart docker right
  after to re-sync published ports. Cold boot has no such race because dockerd starts after nftables.

## Documentation

This page is the canonical bifrost documentation.
