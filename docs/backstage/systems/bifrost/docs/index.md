# System: bifrost

The bifrost system is an ASUS NUC 14 Essential mini-server. It runs NixOS as the docker-lane host. It
runs the LLM API gateway (new-api) and sparkDash monitoring for the DGX Sparks. It also runs the
Tailscale exit node and LAN subnet router, plus the Arcane edge agent. It ships host metrics and
logs to the central stores.

> **Successor to bifrostix:** bifrostix (NUC7i5) was the NixOS docker-lane pilot host. It retired in December 2026. bifrost inherits the name, the address, and the workloads.

## Hardware

| Device                | CPU/SoC    | OS    | OS Disk     | Data Disk | RAM   | Purpose |
| --------------------- | ---------- | ----- | ----------- | --------- | ----- | ------- |
| ASUS NUC 14 Essential | Intel N250 | NixOS | 256 GB NVMe | —         | 16 GB | AI-Edge |

The 2.5GbE NIC is a Realtek RTL8125D/BG-CG. It uses the `r8169` driver and MAC address
`48:21:0b:71:f2:40`. The host names the interface `eno1`.

## What it hosts

- **new-api** — LLM API gateway. Traefik serves [https://techtales.ai](https://techtales.ai) (apex
  domain). The container publishes port 3000 on host loopback only. Traefik reaches it over the
  internal `apps` network. See the `new-api` component.
- **sparkDash** — DGX Spark monitoring dashboard ([https://sparkdash.techtales.ai](https://sparkdash.techtales.ai)). Port 5555 stays on host loopback. The dashboard dials the Sparks over the LAN with SSH. See the `sparkdash` component.
- **traefik** — LAN reverse proxy on `80`/`443` with Cloudflare DNS-01 certificates.
- **tailscale** — tailnet membership, exit node, and LAN subnet router (`192.168.1.0/24`, `192.168.30.0/24`, `192.168.100.0/24`). See the `tailscale` component.
- **arcane-agent** — outbound edge agent to the Arcane manager on the utility cluster (ADR 0028). No inbound port.
- **node-exporter + smartctl-exporter** — host and NVMe SMART metrics, loopback only. `node-exporter` is one compose project holding both. The local vmagent scrapes them.
- **vmagent** — remote-writes host metrics to the central VictoriaMetrics store (`metrics.techtales.io`) with `host=bifrost`. It scrapes five local targets and accepts the harden-verify push on `127.0.0.1:8429`.
- **victoria-logs-collector (vlagent)** — ships three streams to central VictoriaLogs:
  `/var/log/messages*` as `app="syslog"`, `/var/log/audit/audit.log` as `app="audit"`, and the
  Docker json logs under `/persistent/docker/containers` as `app="containers"`. The container sets
  `TZ=Europe/Vienna` to match the rsyslog timestamps.
- **doco-cd** — the GitOps poller that deploys everything above. Arcane owns its container lifecycle through gitops sync (ADR 0024). doco-cd never manages itself.

## Deployment

doco-cd polls this repository with `target: bifrost` and applies `docker/.doco-cd.bifrost.yaml`.
Each service directory under `docker/bifrost/` holds a thin compose include shim. The shim pulls
the shared service definition from `docker/deploy/<svc>/compose.yaml`. Host-relative paths
(env_file, bind mounts) resolve against the host directory.

Deploy secrets live on the persistent subvolume in `/persistent/doco-cd/`: `age-keys.txt`,
`webhook_secret`, `compose.yaml`, and `.env`. Each service keeps its secrets in a committed
`sops.env`, encrypted to the bifrost age recipient (`docker/bifrost/.*/sops\.env$` in `.sops.yaml`).
Impermanence wipes the root filesystem at every boot, so these files must stay under `/persistent`. The
`/etc/ssh` host keys survive too (see Impermanence, boot, and recovery).

## Current state

| Item          | Value                                                                                                                                                                                            |
| ------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Hardware      | ASUS NUC 14 Essential (Intel N250), 16 GB RAM, 256 GB NVMe                                                                                                                                       |
| OS            | NixOS, flake-built from `nixos/` in this repo. The nixpkgs pin is in `nixos/flake.lock`                                                                                                          |
| Kernel        | LTS kernel via `boot.kernelPackages` (pin in `nixos/modules/docker-lane.nix`)                                                                                                                    |
| Boot          | systemd-boot on a vfat ESP. Impermanence wipes `@` root at every boot. `/nix` and `/home` are separate subvols                                                                                   |
| Swap          | zram only (no disk swap, no swapfile)                                                                                                                                                            |
| Network       | systemd-networkd, DHCP only, fixed lease `192.168.100.10` (UniFi reservation keyed to the DUID). NIC `eno1` (MAC `48:21:0b:71:f2:40`, RTL8125D, `r8169` in initrd). LLMNR disabled               |
| Tailnet       | exit node and subnet router. Advertises `192.168.1.0/24`, `192.168.30.0/24`, `192.168.100.0/24` plus the exit-node prefixes. Read the live node address with `tailscale status` in the container |
| SSH           | port 22, source-pinned to jarvis (`192.168.30.100`) and red (`192.168.30.20`) via `security.hardening.sshAllowFrom`. Initrd escape lane on `:2222`                                               |
| Host services | sshd, dockerd, timesyncd, nftables, journald+syslog, auditd, earlyoom, resolved, nscd, harden-verify.timer                                                                                       |
| Docker        | overlay2 on btrfs at `/persistent/docker`, daemon-default json-file 10m x 3                                                                                                                      |
| Firewall      | nftables `inet filter`, input default-deny, SSH throttled 30/min (burst 20)                                                                                                                      |
| Hardening     | Phase A (`nixos/modules/hardening.nix`) plus impermanence (`bifrost-fs.nix`) and the verify-suite (`verify.nix`). See Hardening and verification                                                 |
| Backups       | new-api SQLite replicates to silo via the litestream sidecar. See State and backups                                                                                                              |

## Verify live state

Verify the live state instead of trusting this page. All probes run over SSH as root.

| Probe             | Command                                                                                                                       | Expect                                                                               |
| ----------------- | ----------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------ |
| Firewall live     | Run `nft list ruleset` and count `policy drop` occurrences                                                                    | 1 — input only. Forward and output stay accept                                       |
| Core services     | `systemctl is-active nftables sshd docker`                                                                                    | `active` x3                                                                          |
| Sysctls persisted | `sysctl -n kernel.yama.ptrace_scope kernel.softlockup_panic`                                                                  | `1` and `1`                                                                          |
| Router sysctl     | `sysctl -n net.ipv4.conf.all.src_valid_mark`                                                                                  | `1` (tailscale fwmark routing)                                                       |
| Docker contract   | `docker info --format '{{.Driver}} {{.LoggingDriver}}'`                                                                       | `overlay2 json-file`                                                                 |
| Tailscale role    | `docker exec tailscale tailscale status`                                                                                      | The bifrost line shows `offers exit node`                                            |
| Tailscale routes  | `docker exec tailscale tailscale debug prefs`                                                                                 | Exit prefixes plus the three LAN subnets                                             |
| Verify timer      | `systemctl list-timers harden-verify.timer`                                                                                   | A next run within 10 minutes                                                         |
| Hardening verify  | Query `harden_last_run_unix{host="bifrost"}` and `harden_check_ok{host="bifrost"}` on the central VictoriaMetrics store       | Fresh timestamp and all series `1`                                                   |
| Deployer health   | `docker inspect doco-cd --format '{{.Config.Image}} {{.State.Health.Status}}'`                                                | `healthy`. The image tag names the live pin                                          |
| Deployer metrics  | `curl -s 127.0.0.1:9120/metrics`                                                                                              | `doco_cd_*` families present                                                         |
| Central metrics   | Query `up{host="bifrost"}` on the central VictoriaMetrics store                                                               | Five series at value 1 (node-exporter, smartctl-exporter, doco-cd, vlagent, vmagent) |
| Central logs      | Query VictoriaLogs for `hostname:"bifrost"` with `app="syslog"`, `app="containers"`, and `app="audit"`                        | All three streams carry recent rows                                                  |
| Declarative no-op | Run `cd /root/nixos && nixos-rebuild switch --flake .#bifrost` (seeded copy of this repo's `nixos/` tree, not a git checkout) | `Done.` with no diff                                                                 |
| Seed matches repo | Run `diff -r /tmp/nixos /root/nixos` after `git archive origin/main nixos` from jarvis                                        | No diff and no "Only in" lines                                                       |

## Hardening and verification

- Hardening Phase A comes from `nixos/modules/hardening.nix` and ADR 0026. It sets the sshd policy, the nftables default-deny input ruleset, the sysctl baseline, auditd, earlyoom, and the journald seal.
- `nixos/modules/verify.nix` runs `harden-verify.timer` every 10 minutes (first run 300 seconds
  after boot). The service writes `harden_check_ok{host="bifrost",check="<name>"}` and
  `harden_last_run_unix{host="bifrost"}` to `/var/lib/harden-verify/harden.prom`. It posts them to
  the local vmagent at `127.0.0.1:8429`.
- The listener contract comes from `services.hardenVerify` in `nixos/hosts/bifrost.nix`. Allowed
  public ports: `22`, `80`, `443`. Allowed loopback ports: `8429`, `9100`, `9500`, `9633`,
  `9120`, `8080`, `53`. The host disables LLMNR (`5355`) and excludes it from both lists.
- vmagent scrapes five local targets: `node-exporter` (`127.0.0.1:9100`), `smartctl-exporter`
  (`127.0.0.1:9633`), `doco-cd` (`127.0.0.1:9120`), `vlagent` (`127.0.0.1:9500`), and itself
  (`127.0.0.1:8429`). All five carry `host="bifrost"` from `docker/bifrost/vmagent/scrape.yaml`.
- The verify-suite also audits the Tailscale advertised routes on bifrost (`ts_advertised_routes`). The expected set is the exit-node prefixes `0.0.0.0/0` and `::/0` plus `192.168.1.0/24`, `192.168.30.0/24`, and `192.168.100.0/24`.
- Alert rules live in `kubernetes/utility/apps/observability/vmalert/app/rules.configmap.yaml`. The relevant rules are:
  - `HostTelemetrySilentBifrost` — critical when `up{job="vmagent",host="bifrost"}` is absent for 15 minutes.
  - `HostScrapeFailing` — warning when one job has `up == 0` for 10 minutes.
  - `HostHardenCheckFailing` — warning when any `harden_check_ok == 0` for 20 minutes.
  - `HostHardenSuiteStale` — warning when `harden_last_run_unix{host="bifrost"}` is absent for 30 minutes.
  - `SmartctlExporterNoDiskData` — warning when the exporter is up with no disk temperature series.
  - `HostScrapeFleetGone` — critical when no docker host scrape exists.

Open hardening debt:

- Debug console posture remains from the PoC era. `bifrost-fs.nix` enables `systemd.journald.forward_to_console=1`, `loglevel=7`, and `systemd.emergencyAccess=true`. Revisit at Phase C hardening.
- Phase C (LUKS2 + TPM2), Phase D (update automation), and the forward-chain/egress policy remain open (ADR 0026 and the `hardening.nix` header).

## Impermanence, boot, and recovery

- Impermanence wipes the root subvolume `@` from the read-only `@base` snapshot at every boot
  (`nixos/hosts/bifrost-fs.nix`, `nixos/modules/impermanence-btrfs.nix`). `/nix` and `/home` are
  separate subvolumes and stay untouched. `/boot` is a vfat ESP.
- The persistent subvolume `@persistent` mounts at `/persistent`. `@docker` mounts at
  `/persistent/docker` as the Docker data root. `@journal` mounts at `/var/log/journal`. The
  allow-list child subvolumes mount at `/etc/ssh`, `/var/lib/nixos`, `/var/lib/systemd`,
  `/var/log/audit`, and `/root/nixos`, all with `neededForBoot`.
- `/etc/ssh` keeps the SSH host keys across reboots. The other `/etc` paths do not survive a root wipe. `/etc/machine-id` is deterministic (`f3257d959b2a74d49a83377534040ed0`), so the DUID-based fixed lease stays stable.
- `/root/nixos` holds a seeded copy of this repo's `nixos/` tree for on-host rebuilds. It is not a git checkout. `/root/nixos/flake.nix` builds `.#bifrost`.
- Initrd SSH listens on `:2222` before the nftables ruleset loads. The initrd includes the `r8169` NIC driver and the `vfat`/`nls_*` modules, so the rescue shell can mount the ESP.
- The boot chain writes failure evidence and recovers on its own. `impermanence-boot-dump` runs at
  `emergency.target`, saves the journal and `dmesg` to the ESP and `/persistent/debug`, and reboots.
  `impermanence-switch-deadman` runs after a failed `initrd-switch-root.service`, saves the same
  evidence, and triggers a sysrq reboot (`kernel.sysrq=1`). `systemd.emergencyAccess=true` gives a
  console shell in the initrd.

## State and backups

| State                    | Location                                              | Protection                                                                    |
| ------------------------ | ----------------------------------------------------- | ----------------------------------------------------------------------------- |
| new-api SQLite           | named volume `new-api_data` (`/data/one-api.db`)      | litestream sidecar replicates to silo. Bucket `litestream`, prefix `new-api/` |
| new-api litestream state | named volume `new-api_litestream-state`               | Rebuilds from the replica when lost                                           |
| traefik ACME state       | named volume `traefik_config` (`/certs`)              | No backup. Holds the ACME account key and certificate state                   |
| Arcane agent identity    | named volume `arcane-agent_data` (`/app/data`)        | No backup. Losing it forces re-enrollment                                     |
| Tailscale node identity  | named volume `tailscale_data` (`/var/lib/tailscale`)  | No backup. Losing it forces re-registration and route/exit approval           |
| sparkDash state          | named volumes `sparkdash_config`, `sparkdash_secrets` | No backup. Losing them requires a new key on each Spark and the unit list     |

Restore drills and the seed test live in `docker/bifrost/README.md#litestream-backups`. Run the
restore drill once per quarter and before any first boot on a fresh host. Do not start new-api on
an empty database while the sidecar runs. It would replicate the empty database over the replica.

## NixOS operational notes

- Apply one risky control per rebuild. Gate each rebuild behind a reboot. Every rebuild so far self-recovered after a clean reboot.
- SSH is source-pinned in `nixos/hosts/bifrost.nix`. Nftables drops new SSH connections from any
  other source address before sshd. It logs the drops with a rate limit of 10 per minute and prefix
  `nft-input-drop:`. The initrd SSH on port 2222 boots outside the ruleset and is the recovery lane.
- Firewall changes carry a dead-man rollback timer. The timer runs
  `systemd-run --on-active=180s <previous-generation>/bin/switch-to-configuration switch`. Disarm
  it only after you prove fresh SSH sessions work. Note: `systemctl abort` leaves a transient timer
  pending. Stop it explicitly.
- An nftables service restart mid-run deletes Docker's iptables-nft tables. The unit fixes this
  itself: `nftables.service` carries an `ExecStartPost` step that restarts docker when docker is
  already active (guard in `nixos/modules/hardening.nix`). Prove it with `systemctl cat nftables.service`
  and `nft list tables` — `table ip nat` must be present. Hardening verify audits the same fact as
  `docker_nft_tables`. Cold boot has no such race because dockerd starts after nftables, and the
  guard skips then.

## Documentation

This page is the canonical bifrost system documentation. The operator runbook for the stacks lives
in `docker/bifrost/README.md`. Workload detail lives in the `new-api`, `sparkdash`, and `tailscale`
components. This page documents the host-only services (`traefik`, `doco-cd`,
`node-exporter`/`smartctl-exporter`, `vmagent`, `vlagent`, `arcane-agent`).
