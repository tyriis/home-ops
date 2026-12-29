# System: bifrost

The bifrost system is an ASUS NUC 14 Essential mini-server. It runs NixOS as the docker-lane host. Its purposes are: LLM API gateway (new-api), sparkDash monitoring for the DGX Sparks, tailnet exit node, and Arcane edge agent host.

> **Successor to bifrostix:** bifrostix (NUC7i5) was the NixOS docker-lane pilot host. It retired in December 2026. bifrost inherits the name, the address, and the workloads.

## Hardware

| Device                | CPU/SoC    | OS    | OS Disk     | Data Disk | RAM   | Purpose |
| --------------------- | ---------- | ----- | ----------- | --------- | ----- | ------- |
| ASUS NUC 14 Essential | Intel N250 | NixOS | 256 GB NVMe | —         | 16 GB | AI-Edge |

## What it hosts

- **new-api** — LLM API gateway. Traefik serves [https://techtales.ai](https://techtales.ai) (apex
  domain). The container publishes port 3000 on host loopback only. Traefik reaches it over the
  internal `apps` network. See the `new-api` component.
- **sparkDash** — DGX Spark monitoring dashboard ([https://sparkdash.techtales.ai](https://sparkdash.techtales.ai)). Port 5555 stays on host loopback. The dashboard dials the Sparks over the LAN with SSH. See the `sparkdash` component.
- **traefik** — LAN reverse proxy on `80`/`443` with Cloudflare DNS-01 certificates.
- **tailscale** — tailnet membership and the fleet's exit-node duty. See the `tailscale` component.
- **arcane-agent** — outbound edge agent to the Arcane manager on the utility cluster (ADR 0028). No inbound port.
- **node-exporter + smartctl-exporter** — host and NVMe SMART metrics, loopback only. `node-exporter` is one compose project holding both. The local vmagent scrapes them.
- **vmagent** — remote-writes host metrics to the central VictoriaMetrics store (`metrics.techtales.io`) with `host=bifrost`.
- **victoria-logs-collector (vlagent)** — ships `/var/log/messages*` as `app="syslog"` and the Docker json logs under `/persistent/docker/containers` as `app="containers"` to the central VictoriaLogs.
- **doco-cd** — the GitOps poller that deploys everything above. Arcane owns its container lifecycle through gitops sync (ADR 0024). doco-cd never manages itself.

## Deployment

doco-cd polls this repository with `target: bifrost` and applies `docker/.doco-cd.bifrost.yaml`.
Each service directory under `docker/bifrost/` holds a thin compose include shim. The shim pulls
the shared service definition from `docker/deploy/<svc>/compose.yaml`. Host-relative paths
(env_file, bind mounts) resolve against the host directory.

Deploy secrets live on the persistent subvolume: `/persistent/doco-cd/age-keys.txt` and
`/persistent/doco-cd/webhook_secret`. Impermanence wipes the root filesystem at every boot,
so nothing under `/etc` survives — the bootstrap compose and its `.env` also live under
`/persistent/doco-cd/`.

## Current state

| Item          | Value                                                                                                     |
| ------------- | --------------------------------------------------------------------------------------------------------- |
| Hardware      | ASUS NUC 14 Essential (Intel N250), 16 GB RAM, 256 GB NVMe                                                |
| OS            | NixOS 27.05, flake-built from `nixos/` in this repo                                                       |
| Kernel        | LTS kernel via `boot.kernelPackages` (`nixos/modules/docker-lane.nix`)                                    |
| Boot          | systemd-boot, EFI, btrfs root (subvol `@` — impermanence, `/persistent`)                                  |
| Swap          | zram only (no disk swap, no swapfile)                                                                     |
| Network       | systemd-networkd, fixed lease 192.168.100.10 (UniFi reservation, DUID)                                    |
| Tailnet       | exit node. Read the live node address with `tailscale status` in the container                            |
| SSH           | port 22, source-pinned to jarvis and red (`security.hardening.sshAllowFrom`). Initrd escape lane on :2222 |
| Host services | sshd, dockerd, timesyncd, nftables, journald+syslog, auditd, earlyoom, resolved, nscd                     |
| Docker        | overlay2 on btrfs, daemon-default json-file 10m x 3                                                       |
| Firewall      | nftables `inet filter`, input default-deny, SSH throttled 30/min                                          |
| Hardening     | Phase A — `nixos/modules/hardening.nix`, ADR 0026                                                         |
| Backups       | new-api SQLite replicates to silo via the litestream sidecar                                              |

## Verify live state

Verify the live state instead of trusting this page. All probes run over SSH as root.

| Probe             | Command                                                                                                  | Expect                                                                               |
| ----------------- | -------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------ |
| Firewall live     | Run `nft list ruleset` and count `policy drop` occurrences                                               | 1 — input only. Forward and output stay accept                                       |
| Core services     | `systemctl is-active nftables sshd docker`                                                               | `active` x3                                                                          |
| Sysctls persisted | `sysctl -n kernel.yama.ptrace_scope kernel.softlockup_panic`                                             | `1` and `1`                                                                          |
| Router sysctl     | `sysctl -n net.ipv4.conf.all.src_valid_mark`                                                             | `1` (tailscale fwmark routing)                                                       |
| Docker contract   | `docker info --format '{{.Driver}} {{.LoggingDriver}}'`                                                  | `overlay2 json-file`                                                                 |
| Tailscale role    | `docker exec tailscale tailscale status`                                                                 | The bifrost line shows `offers exit node`                                            |
| Deployer health   | `docker inspect doco-cd --format '{{.Config.Image}} {{.State.Health.Status}}'`                           | `healthy`. The image tag names the live pin                                          |
| Deployer metrics  | `curl -s 127.0.0.1:9120/metrics`                                                                         | `doco_cd_*` families present                                                         |
| Central metrics   | Query `up{host="bifrost"}` on the central VictoriaMetrics store                                          | Five series at value 1 (node-exporter, smartctl-exporter, doco-cd, vlagent, vmagent) |
| Central logs      | Query VictoriaLogs for `hostname:"bifrost"` with `app="syslog"` and `app="containers"`                   | Both streams carry recent rows                                                       |
| Declarative no-op | Run `cd /root/nixos && nixos-rebuild switch --flake .#bifrost` (on-host checkout. Repo path is `nixos/`) | `Done.` with no diff                                                                 |

## NixOS operational notes

- Apply one risky control per rebuild. Gate each rebuild behind a reboot. Every rebuild so far self-recovered after a clean reboot.
- SSH is source-pinned in `nixos/hosts/bifrost.nix`. Nftables drops a connection from any other address before sshd, with no log line at the gate. The initrd SSH on port 2222 boots outside the ruleset and is the recovery lane.
- Firewall changes carry a dead-man rollback timer. The timer runs
  `systemd-run --on-active=180s <previous-generation>/bin/switch-to-configuration switch`. Disarm
  it only after you prove fresh SSH sessions work. Note: `systemctl abort` leaves a transient timer
  pending. Stop it explicitly.
- An nftables service restart mid-run deletes Docker's iptables-nft tables. The unit fixes this
  itself: `nftables.service` carries an `ExecStartPost` step that restarts docker when docker is
  already active (guard in `nixos/modules/hardening.nix`). Prove it with `systemctl cat
nftables.service` and `nft list tables` — `table ip nat` must be present. Hardening verify audits
  the same fact as `docker_nft_tables`. Cold boot has no such race because dockerd starts after
  nftables, and the guard skips then.

## Documentation

This page is the canonical bifrost system documentation. The operator runbook for the stacks lives in `docker/bifrost/README.md`. Workload detail lives in the `new-api`, `sparkdash`, and `tailscale` components.
