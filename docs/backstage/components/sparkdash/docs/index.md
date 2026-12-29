# sparkdash

## Overview

sparkDash is the monitoring dashboard for the DGX Sparks. It collects GPU, system, and LLM-server telemetry from each Spark as a remote unit over SSH and renders it in a web dashboard. It runs as a doco-cd stack on the bifrost host.

## Deployment

- Shared compose: `docker/deploy/sparkdash/compose.yaml` — published upstream image `ghcr.io/miaai-lab/sparkdash`, Renovate-maintained tag+digest pin, full hardening set
- Host shim: `docker/bifrost/sparkdash/compose.yaml` (include with `project_directory: .`)
- Registration: `docker/.doco-cd.bifrost.yaml` (`name: sparkdash`, `env_files: [.env]`)
- History: the migration to the published image ran on 2026-12-28 from a local-clone build. We deleted the retired `/persistent/docker/sparkdash` tree.

## State

Two named volumes hold all host state: `sparkdash_config` (`/app/config` — unit list `sparks.json`)
and `sparkdash_secrets` (`/run/ssh` — the monitoring key `id_ed25519`, uid 1000, mode 0600). The
key is deliberately passphrase-less: sparkDash invokes `ssh -o BatchMode=yes` and a prompt can
never be answered. Key restriction (`restrict` + `from=` source pinning) on each Spark provides the
protection instead. The provisioning procedure lives in `docker/bifrost/README.md`.

## Exposure

Traefik serves the dashboard at [https://sparkdash.techtales.ai](https://sparkdash.techtales.ai).
The container port 5555 stays on host loopback and must remain in `loopbackAllowPorts`, never
`publicAllowPorts`. The sparkDash API carries no authentication by design — the trust boundary is the LAN
plus the host firewall.

## Verify live state

| Probe                  | Command                                                                  | Expect                           |
| ---------------------- | ------------------------------------------------------------------------ | -------------------------------- |
| Container health       | `docker inspect sparkdash --format '{{.State.Health.Status}}'`           | `healthy`                        |
| Dashboard over Traefik | `curl -s -o /dev/null -w '%{http_code}' https://sparkdash.techtales.ai/` | `200`                            |
| Loopback publish       | `ss -tlnp \| grep 5555`                                                  | one listener on `127.0.0.1` only |
| Units report           | Read the dashboard and watch for live per-Spark rows                     | every configured unit shows data |
