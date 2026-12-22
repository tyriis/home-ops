# docker

The Docker hosts that run outside Kubernetes. They hold what needs hardware the clusters do not have
(GPUs, large disks, USB devices) or what must survive a Talos upgrade without a scheduler.

This file documents what is true for every host in this directory. Host-specific documentation lives in
Backstage as a **System** per host (`bifrost`, `nas`, `synology-nas`), with the services running on it as
**Components** of that system.

| Host       | Role                                      | Deploy config            |
| ---------- | ----------------------------------------- | ------------------------ |
| `agentix`  | agent host (hindsight, arcane edge agent) | `.doco-cd.agentix.yaml`  |
| `bifrost`  | LLM gateway (`new-api`), sparkDash        | `.doco-cd.bifrost.yaml`  |
| `jarvis`   | LAN-only host (OpenChamber, Hermes)       | `.doco-cd.jarvis.yaml`   |
| `purple`   | GPU workstation                           | `.doco-cd.purple.yaml`   |
| `red`      | GPU workstation                           | `.doco-cd.red.yaml`      |
| `synology` | DSM NAS                                   | `.doco-cd.synology.yaml` |
| `nas`      | NixOS NAS (NFS, ZFS, S3 via silo)         | `.doco-cd.nas.yaml`      |

## Delivery

[doco-cd](https://github.com/kimdre/doco-cd) polls `main` every 180 s and applies the stacks listed in
`.doco-cd.<host>.yaml`. There is no push step and no manual `docker compose up` in normal operation.

A stack removed from a deploy config keeps running: doco-cd does not tear down what it no longer tracks. See [Offboarding a service](#offboarding-a-service).

## Offboarding a service

Work top to bottom. Do the first two steps before anything stops running. Removing a container before its
monitoring leaves a scrape job pointing at nothing. The job then reports `up == 0` and fires
`HostScrapeFailing` after ten minutes.

### Remove monitoring

Drop the job from `docker/<host>/vmagent/scrape.yaml`, remove the endpoint from the Gatus config, and remove
any alert rule keyed on that job name.

### DNS

Remove the record in `techtales-io/terraform-unifi`. Nothing in this repository owns DNS. This step is the
one most often forgotten. It leaves a name resolving to a host that no longer serves it.

### Deploy config

Remove the stack from `docker/.doco-cd.<host>.yaml`, then remove the host directory and the shared blueprint
in `docker/deploy/` if nothing else includes it.

### Teardown on the host

Hosts have no repo checkout. The compose files of a running stack exist only in the deployed revision's
artifacts directory, inside the doco-cd volume. Discover that path from the live container, then run compose
from it:

```sh
DIR=$(docker inspect <service> --format '{{index .Config.Labels "com.docker.compose.project.working_dir"}}')
docker compose --project-directory "$DIR" down -v
```

The `-v` matters: doco-cd never removes volumes, and an orphaned named volume is silent disk growth. Run
the teardown before the next poll moves past that revision.

If that window is gone, remove the containers and volumes by name instead. The project name equals the
deploy config's `name`.

### Networks

Leave the shared `apps` network alone. Other stacks attach to it. A compose `down` keeps the network
regardless, because external networks survive a project teardown.

### Remove secrets

Remove the stack's `.env` and `sops.env`, and remove the matching entries from OpenBao if the Kubernetes
side read them.

Auto-discovery would handle that teardown on its own. No host enables it, and `auto_discovery.delete`
defaults to false. A top-level `destroy` setting removes an explicitly listed stack. No config here uses it.

## Layout

```text
docker/
  deploy/<service>/compose.yaml   shared blueprint, digest-pinned image
  <host>/<service>/compose.yaml   host shim: include + host-only overrides
  <host>/<service>/.env           plain values (TARGET, ports, ACME_EMAIL)
  <host>/<service>/sops.env       SOPS-encrypted secrets, committed
  <host>/vmagent/scrape.yaml      per-host scrape targets
  .doco-cd.<host>.yaml            the stacks that host runs
```

## The include-shim contract

A host shim is a real file, never a symlink:

```yaml
---
include:
  - path: ../../deploy/<service>/compose.yaml
    project_directory: .
```

Three rules follow, and breaking any of them fails quietly:

1. **Compose requires `project_directory: .`** Without it, relative paths inside the shared blueprint (`env_file`, bind mounts) resolve against `docker/deploy/` instead of the host directory.
2. **Do not use symlinks.** They resolve technically but cause redeploy-hash churn (doco-cd #954) and path-escape false positives (v0.74 regressions #1142/#1086/#1152).
3. **Compose replaces list fields, not appends them.** A host that needs one extra flag must re-list the whole field.

`name:` in the deploy config stays equal to the service name even after `working_dir` moves. The compose
project, and therefore the running containers, survive the move instead of a recreate under a new name.

## Secrets

Encrypted values live in `sops.env` with a per-host age recipient (`.sops.yaml`). doco-cd decrypts those
files in place at deploy time. The `env_files` key in the deploy config also makes the values available for
`${VAR}` interpolation in compose.

Application services take credentials as environment variables. doco-cd itself uses compose `secrets:` with
file sources for its age key and webhook secret. Whether app services should follow is open. The
`secrets: environment:` form keeps the value out of `docker inspect`. It is not done yet because a
misspelled `*_FILE` variable fails silently rather than refusing to start.

## Invariants

Enforced by review, not by tooling:

- **No inbound scrape or admin port.** Exporters and agent endpoints bind `127.0.0.1` in the container, and
  the host's own vmagent scrapes them. The only LAN-facing ports are Traefik's `80`/`443` and services
  deliberately published for LAN use.
- **Bounded logs.** Every service carries a `json-file` block with `max-size: 10m`, `max-file: "3"` and the
  label list VictoriaLogs ships as attributes. It lives in the shared blueprint, so a new host inherits it.
- **Bounded memory and pids.** Every service carries `mem_limit` and `pids_limit` in the shared blueprint,
  sized from measured `memory.peak` and `pids.current`, so one leaking container cannot take its host down.
  Exempt on purpose: the GPU stacks (`unsloth`, `comfyui`) and `minio`, whose real footprint is
  unknown or is ZFS cache rather than pressure. No CPU limits anywhere — the GPU hosts peak at 100 percent
  CPU and a cap would trade throughput for isolation. Docker defaults `memory-swap` to twice
  `mem_limit`, so these are soft caps until a service sets `memswap_limit` equal to `mem_limit`.
  Every `tmpfs` mount inside a capped service carries an explicit `size=`, because tmpfs pages are
  charged to the cap.
- **One egress, one token.** vmagent remote-writes to the central VictoriaMetrics store through vmauth. No
  host accepts inbound metrics traffic.
- **Digest-pinned images.** Renovate raises the bumps. Nothing applies automatically.

## Monitoring

Each host runs `vmagent` (metrics, remote-write) and `victoria-logs-collector` (logs, tailing container json
files plus the host's own syslog). vmalert evaluates alerts centrally. Gatus probes route availability.

The fleet carries two deliberate blind spots:

- **A dead vmagent is silent.** `HostScrapeFailing` needs an `up` series at 0, and a dead vmagent writes no
  series at all. The other always-on hosts satisfy the fleet-level `absent()` rule.
- **Workstations are off by policy.** The host-down rules exclude `red`, `purple`, `hades` and `carbon`,
  so their failures do not page.

## Editing files here

The repository's comment policy says comments are anchors, not documentation. In this directory that means:

- **Edit-time constraints stay inline**, one line, next to what they constrain — the `project_directory: .`
  requirement in a shim, or the fact that compose replaces list fields.
- **Everything else belongs here or on the host's Backstage page.** A repeated header block drifts. This
  file does not.

## Known exceptions

- **sparkDash on bifrost runs outside this repository** — no compose file, no digest pin, no update path.
- **Synology disabled the smartctl exporter** (`ENABLE_SMARTCTL_EXPORTER=0`) until 2026-11, so its disk
  health was absent from the central store before then.
