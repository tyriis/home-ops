# bifrost

ASUS NUC 14 Essential (Intel N250) mini-server. Purpose: **LLM API gateway** (new-api) + **sparkDash host** (monitoring for
the DGX Sparks).

**LAN-facing** — services serve the trusted LAN. The host nftables input policy is default-deny.
bifrost runs Tailscale as the fleet exit node since 2026-12-08 (PR #12379) — see
`docker/bifrost/tailscale/` and the `tailscale` component. Joining the Sparks themselves to the
tailnet is still open (see [Future: tailnet + YubiKey ssh-agent](#future-tailnet--yubikey-ssh-agent)).

## Services

| Service       | Host port        | Deploy config           | Compose                                                                  |
| ------------- | ---------------- | ----------------------- | ------------------------------------------------------------------------ |
| new-api       | `127.0.0.1:3000` | `.doco-cd.bifrost.yaml` | `deploy/new-api` (digest-pinned image)                                   |
| traefik       | `80`/`443`       | `.doco-cd.bifrost.yaml` | `deploy/traefik` (tag-pinned image, bifrost include shim)                |
| sparkDash     | `127.0.0.1:5555` | `.doco-cd.bifrost.yaml` | `deploy/sparkdash` (published ghcr image) + host shim                    |
| arcane-agent  | — (outbound)     | `.doco-cd.bifrost.yaml` | `deploy/arcane-agent` (digest-pinned image)                              |
| node-exporter | `127.0.0.1:9100` | `.doco-cd.bifrost.yaml` | `deploy/node-exporter` (also runs smartctl-exporter at `127.0.0.1:9633`) |
| tailscale     | — (outbound)     | `.doco-cd.bifrost.yaml` | `deploy/tailscale` (exit node)                                           |
| vmagent       | `127.0.0.1:8429` | `.doco-cd.bifrost.yaml` | `deploy/vmagent` (metrics shipper)                                       |
| vlagent       | `127.0.0.1:9500` | `.doco-cd.bifrost.yaml` | `deploy/victoria-logs-collector` (log shipper, see below)                |

doco-cd itself runs from a host-side bootstrap under `/persistent/doco-cd/` . Arcane gitops sync
owns its lifecycle (ADR 0024), never doco-cd — its entry stays commented out of the deploy config.

**Log shipping:** `victoria-logs-collector/` tails two streams and ships them to VictoriaLogs (`https://logs.techtales.io`)
through vmauth with the bifrost unit token. The stack requires `TZ=Europe/Vienna`: rsyslog stamps
the file in local CEST and vlagent parses those timestamps in the container timezone — without it
the lines ship with a 2h-future timestamp and fall outside every default Grafana time range.

**Host syslog stream:** `/var/log/messages*` (journald-forwarded via rsyslog) carries sshd, host daemons,
and kernel messages. The collector bind-mounts `/var/log` as `/var/log:ro` and tails the glob
`messages*` as `app="syslog"`.

**Container logs stream:** Docker runs with `--log-driver=json-file` as the daemon default
(NixOS docker-lane baseline), so every container writes structured JSON logs with compose labels
embedded as `attrs`. Those logs live at the data root
`/persistent/docker/containers/*/*-json.log` (persistent subvolume, writable btrfs). The collector
bind-mounts that directory as `/host/containers:ro` and tails `*-json.log` as `app="containers"`,
with the embedded `attrs.*` carrying the compose labels (same query shape as synology/truenas).

Host syslog shipping stays regardless: `sshd`, kernel, and the
NixOS activation scripts live only in `/var/log/messages`. The
`containers` glob is live by default (json-file is the daemon baseline). The
`sops.env` there must hold `VL_TOKEN` = the `VMAUTH_TOKEN_BIFROST` value from the `vmauth-tokens`
secret (`kubernetes/utility/apps/observability/victoria-auth/app/secrets.sops.yaml`). Encrypt it with
the bifrost recipient (`docker/bifrost/.*/sops\.env`). **The glob is `/var/log/messages*`, not a
single path, and the collector mounts `/var/log` as a directory — this is a bug fix, not style.** logrotate
runs with `copytruncate = true` (size 50M, rotate 4): copytruncate truncates the file in place, the inode
stays the same, and the tailer never loses the path. Restarting a wedged collector
logs `rotated log file not found (inode=...)` and skips the gap — lines in rotated files already
deleted/compressed (.gz is unreadable to vlagent) are lost for good.

Per-service layout: each service dir holds a **real** thin `compose.yaml` **include shim** plus its
host state. The shim `include:`s the shared service definition from `docker/deploy/<svc>/` with
`project_directory: .`, so relative paths inside the shared compose (`env_file`, the sparkDash
build context, the `./data` / `./config` / `./keys` binds) resolve against this host directory,
not the deploy dir. Why a shim: doco-cd runs compose in `working_dir` and hard-fails with
"no compose files found" unless a compose file is resolvable there. **Symlinks into the working
dir are intentionally avoided** — they resolve technically but are a known source of redeploy-hash
churn (doco-cd #954) and path-escape false positives (v0.74 regressions #1142/#1086/#1152). No
host in this repo uses them.

`.env` holds plain values (`TARGET`, ports), `sops.env` holds sops-encrypted secrets (committed
placeholders here must be replaced with real sops-encrypted files before first deploy:
`sops docker/bifrost/<svc>/sops.env`).

## Deploy

doco-cd on bifrost polls this repo with `target: bifrost` (`TARGET=bifrost` in each service `.env`) and
applies `docker/.doco-cd.bifrost.yaml`. Before the first deploy:

- Clone + pin the sparkDash source on the host (doco-cd never pulls it, and git ignores the clone):

  ```bash
  git clone https://github.com/MiaAI-Lab/sparkDash.git docker/deploy/sparkdash/sparkDash
  git -C docker/deploy/sparkdash/sparkDash checkout v2.70.0
  ```

- Provision SSH keys on the Sparks (below) and place the private key at
  `docker/bifrost/sparkdash/keys/id_ed25519` (**mode 0600**, gitignored).
- Seed `docker/bifrost/sparkdash/config/sparks.json` from the skeleton in `docker/deploy/sparkdash/`
  (replace the PLACEHOLDER IPs) or just add units through the sparkDash UI.
- new-api first deploy (before the service starts):
  - `.sops.yaml` has the bifrost creation rule (`docker/bifrost/.*/sops\.env$`). The matching
    **private** age key must be present in bifrost's doco-cd keyfile
    (`/persistent/doco-cd/age-keys.txt` — impermanence wipes `/etc` at every boot, so the keyfile
    lives on the persistent subvolume)
    or doco-cd cannot decrypt `sops.env` at deploy time.
  - On the bifrost host, the data volume must be owned by the service UID (Docker creates
    named volumes root-owned. UID 1001 could not write it otherwise):

    ```bash
    docker volume create new-api_data
    docker run --rm -v new-api_data:/data alpine chown 1001:1001 /data
    ```

  - `WEB_HOST=127.0.0.1` publishes the port on loopback only. Traefik reaches the
    gateway over the internal `apps` network, and the host nftables input policy
    drops all new connections but 22 — a wider bind adds exposure, not reachability.
    On a fresh install, complete the web setup wizard **immediately** (the setup
    app does not authenticate the setup endpoint until the admin account exists) and enable 2FA.
    If a first-boot browser from another machine is unavoidable, bind `0.0.0.0`
    only for that window and revert.
- traefik first deploy (before the service starts):
  - Set the Let's Encrypt registration email in `docker/bifrost/traefik/.env`
    (uncomment `ACME_EMAIL=`) — compose fails fast until you provide it.
  - Replace the sops placeholder with the real Cloudflare DNS API token (Zone:DNS:Edit,
    scoped token — same age-keyfile requirement as new-api above):

    ```bash
    mise exec -- sops docker/bifrost/traefik/sops.env
    ```

  - Pre-create the ACME store on the host — Docker creates a missing bind-mounted file target
    as a **directory** and traefik then fails to start (gitignored
    runtime state, holds the ACME account private key — never commit it):

    ```bash
    mkdir -p docker/bifrost/traefik/certs && touch docker/bifrost/traefik/certs/acme.json
    chmod 600 docker/bifrost/traefik/certs/acme.json
    ```

  - `WEB_IP=0.0.0.0` publishes 80/443 on all bifrost interfaces (LAN reverse proxy).
- arcane-agent first deploy (before the service starts):
  - bifrost runs only the **Arcane edge agent** — the manager itself lives on the utility cluster
    (`https://arcane.techtales.io`, ADR 0028). The agent dials out over a gRPC tunnel. It opens no
    inbound port and Traefik routes nothing for it.
  - `docker/bifrost/arcane-agent/sops.env` holds the `ARCANE_AGENT_TOKEN` (an `arc_etkn_…` enrollment
    token, minted per agent in the manager UI per the arcane-manager-agent-ops procedure) that
    doco-cd decrypts at deploy time using bifrost's age keyfile
    (`/persistent/doco-cd/age-keys.txt`) — the same requirement as new-api/traefik.
  - `ARCANE_MANAGER_API_URL` must be set in `docker/bifrost/arcane-agent/.env` (compose fails fast
    with `:?` guards otherwise).
  - The agent mounts `/var/run/docker.sock` read-write by design — it supervises compose projects,
    including the doco-cd container (ADR 0024). Treat the manager's credential to this host as
    root-equivalent on the host.
- Let doco-cd deploy (or `docker compose up -d` in a service dir for a manual test).

## sparkDash

The live container is still built from a local clone at
`/persistent/docker/sparkdash`. It is outside doco-cd. The repo now also
holds a compose for the **published upstream image**. Renovate maintains the
tag+digest pin of `ghcr.io/miaai-lab/sparkdash`. The files are the shared
`docker/deploy/sparkdash/compose.yaml` and the host shim
`docker/bifrost/sparkdash/`. We verified the published image on amd64: it
runs healthy under the full hardening set of this compose. The stack is
registered in `.doco-cd.bifrost.yaml`, so doco-cd deploys it once the old
container no longer holds `container_name: sparkdash` and port `5555`.

Cutover (operator executes):

1. Seed the named volumes once from the old stack tree on bifrost (commands below).
2. Refresh `docker/bifrost/sparkdash/sops.env` with a new token value and re-encrypt it with sops (bifrost recipient). The current file carries the live token, and that token once lived in plaintext in the host compose.
3. Stop and delete the old container, then let doco-cd deploy.
4. Verify the image reference, `healthy` status, the dashboard over Traefik, and that the Sparks still report (proves the SSH key landed). Delete the old stack dir after a soak window.

The container runs as uid 1000, and Docker creates volumes root-owned, so the seeding commands must chown the copied files.
The volumes `sparkdash_config` and `sparkdash_secrets` become the source of truth. The old `/persistent/docker/sparkdash` tree is no longer mounted.

Seeding commands for step 1, run on bifrost:

```bash
docker volume create sparkdash_config
docker volume create sparkdash_secrets
docker run --rm \
  -v /persistent/docker/sparkdash/config:/src:ro \
  -v sparkdash_config:/dst \
  alpine sh -c 'cp -a /src/. /dst/ && chown -R 1000:1000 /dst'
docker run --rm \
  -v /persistent/docker/sparkdash/secrets:/src:ro \
  -v sparkdash_secrets:/dst \
  alpine sh -c 'cp /src/sparkdash_ed25519 /dst/id_ed25519 && chmod 600 /dst/id_ed25519 && chown -R 1000:1000 /dst'
```

## SSH key provisioning on the DGX Sparks

sparkDash monitors the Sparks as **remote units** (`isLocal: false`) over SSH.

On **bifrost**, generate one monitoring key (reused for all Sparks):

```bash
ssh-keygen -t ed25519 -N "" -C "sparkdash@bifrost" -f docker/bifrost/sparkdash/keys/id_ed25519
chmod 600 docker/bifrost/sparkdash/keys/id_ed25519
```

> ⚠️ **The key MUST be passphrase-less.** sparkDash invokes `ssh -o BatchMode=yes`
> (`server/collectors/ssh.js`). There is no TTY, so a passphrase prompt can never be answered and
> auth fails silently. Passphrase protection is instead achieved via source-pinning + `restrict`
> (and later the YubiKey/ssh-agent upgrade below).

On **each Spark**, create a dedicated low-privilege user and install the public key:

```bash
# on the Spark
sudo adduser --disabled-password --gecos "" sparkdash
sudo -u sparkdash mkdir -m 700 ~/.ssh
sudo -u sparkdash tee -a ~/.ssh/authorized_keys
# paste: restrict,from="192.168.1.<BIFROST_LAN_IP>" <contents of id_ed25519.pub>
sudo -u sparkdash chmod 600 ~/.ssh/authorized_keys
```

`restrict` strips PTY/port-forwarding/etc., and `from="192.168.1.<BIFROST_LAN_IP>"` pins the key to
bifrost's LAN address — a stolen key is useless from any other source IP. sparkDash only needs plain
exec (metrics commands + `echo ok` tests), which `restrict` allows.

Notes:

- SSH must listen on the **default port 22** on the Sparks — sparkDash's unit schema has no
  per-unit SSH-port field.
- sparkDash connects as the unit's `ssh.user` (`sparkdash` in `config/sparks.json`).

## litestream backups

`new-api` is the only application with a stateful store on this host (the Arcane agent and
traefik keep only their own volume/ACME state). The `litestream` sidecar added to the shared
`docker/deploy/new-api/compose.yaml` replicates its SQLite store
(`/data/one-api.db`, WAL mode — verified live 2026-11-25) continuously to MinIO. Tenant identity is the app, not the host:
bucket `litestream`, prefix `new-api/`, MinIO user `litestream-new-api`
(readonly sibling `litestream-new-api-ro` for restores). Terraform source:
techtales-io/terraform-minio PR #517.

- Credentials: `bao kv get infra/minio/iam/nas.techtales.io/litestream-new-api`,
  then `sops docker/bifrost/new-api/litestream.sops.env` to fill the placeholder.
- First deploy, once, before `up`:

  ```bash
  docker volume create new-api_litestream-state
  docker run --rm -v new-api_litestream-state:/var/lib/litestream alpine chown 1001:1001 /var/lib/litestream
  ```

- Watchtower/doco-cd note: the sidecar is one extra container per `new-api`
  deployment. `docker compose up -d` in the host dir converges both services.
- The sidecar mounts the source volume READ-WRITE on purpose: litestream 0.5
  creates coordination tables (`_litestream_seq`, `_litestream_status`) inside
  the source database at startup. A `:ro` source mount fails immediately
  (seed-run proof 2026-11-25). Expect those two extra tables in
  `one-api.db` after the first deploy.
- Split-DNS note: the sidecar service needs the host `dns:` override
  (`192.168.100.1` first) — the daemon default resolver cannot see
  `s3.techtales.io`.

### Seed test on a copy (proven 2026-11-25)

Test replication WITHOUT touching the live database: copy the three SQLite
files to a throwaway volume and point a one-shot `ltseed` container at it.

```bash
docker volume create ltseed-copy
docker run --rm -v new-api_data:/src:ro -v ltseed-copy:/dst \
  alpine sh -c 'cp -a /src/one-api.db /src/one-api.db-wal /src/one-api.db-shm \
  /dst/ && chown 1001:1001 /dst /dst/one-api.db*'
```

The source stack keeps running, so the copy is a hot, non-atomic snapshot:
it can lag a WAL flush and restore to a marginally stale or — rarely, if the
copy straddled a checkpoint — invalid database. Judge a failed
`integrity_check` on the restored copy as a copy artifact, not a pipeline
fault. The live original is never opened for writing by the test. Only the
copy volume gets the rw mount and the coordination tables.

### Restore drill and cutover restore

Restore with the READ-ONLY user (`litestream-new-api-ro`), never the replicating
credential — the rw key is the delete-my-backups key and stays on the host.

```bash
# on a clean machine, from the ro credentials in OpenBao:
litestream restore -o /tmp/restore-check.db \
  s3://litestream/new-api/one-api.db
sqlite3 /tmp/restore-check.db 'PRAGMA integrity_check;'
sqlite3 /tmp/restore-check.db "SELECT count(*) FROM users;"   # compare against live
```

Do this once per quarter, and ALWAYS before a new-api first boot on a fresh
host: restore to the data volume as `/data/one-api.db` BEFORE letting the
stack start, so the gateway never boots an empty database that the sidecar
would then replicate over the replica. Pause doco-cd for this stack during
that window.

## LAN exposure / LLM binding

The sparkDash API is **unauthenticated by design**. The new-api gateway is not — it has an admin web
UI with login, a token-authenticated relay API, built-in rate limiting and optional 2FA. Keep both
on the trusted LAN only (host firewall. Do not forward these ports). LLM servers on the Sparks should be
bound to the **LAN interface** (`llama-server --host 192.168.1.<spark-ip> ...`), not `0.0.0.0`, and
firewalled to bifrost — sparkDash's LLM probes hit the unit LAN IP, and gateway traffic only comes
from bifrost.

## Future: tailnet + YubiKey ssh-agent

Out of scope for now:

- Join the Sparks to the tailnet. Revisit `docker/deploy/tailscale` +
  sparkDash's `tailscaleMonitoring` unit flag once done. bifrost itself joined
  the tailnet as exit node on 2026-12-08 (PR #12379).
- Replace the passphrase-less file key with a YubiKey-backed ssh-agent: reserved mount point and
  wiring live in `docker/deploy/sparkdash/README.md`.
