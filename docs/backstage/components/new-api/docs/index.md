# new-api

## Overview

new-api is the self-hosted LLM API gateway and token relay (New API, a fork of one-api). It fronts
upstream model providers with virtual API keys, usage accounting, rate limiting, and an admin web
UI. The deployment runs as a doco-cd stack on the bifrost host.

## Exposure

Traefik on bifrost serves the gateway at the apex domain
[https://techtales.ai](https://techtales.ai) (router rule `Host(\`techtales.ai\`)`, TLS entry point
443). The container publishes`WEB_HOST=127.0.0.1`on port 3000 — loopback only. Traefik reaches
the app over the internal`apps` Docker network. A wider bind adds exposure without adding
reachability because the host nftables input policy drops everything but the named ports.

The admin UI requires login. Enable 2FA on the admin account. On a fresh install the app does not authenticate the setup endpoint until the admin account exists — complete the wizard immediately (see `docker/bifrost/README.md`).

## Deployment

- Shared compose: `docker/deploy/new-api/compose.yaml` (digest-pinned image, Renovate-maintained)
- Host shim: `docker/bifrost/new-api/compose.yaml` (include with `project_directory: .`, Traefik labels)
- Registration: `docker/.doco-cd.bifrost.yaml` (`name: new-api`, `env_files: [.env]`)
- DNS: Docker forwards container DNS queries to the host systemd-resolved stub. The litestream sidecar resolves `s3.techtales.io` without a `dns:` override.
- State: named volume `new-api_data` holds the SQLite store at `/data/one-api.db` (WAL mode). The service UID is 1001. Chown the volume once at bootstrap.

## Backup

A `litestream` sidecar (same compose project) replicates the SQLite store continuously to MinIO on
silo: bucket `litestream`, prefix `new-api/`, MinIO user `litestream-new-api` with a read-only
sibling for restores. The sidecar mounts the source volume read-write on purpose. The pinned image
creates coordination tables inside the source database. The image pin lives in
`docker/deploy/new-api/compose.yaml`. See `docker/bifrost/README.md` for the restore drills and the
seed test.

## Verify live state

| Probe                    | Command                                                        | Expect                                |
| ------------------------ | -------------------------------------------------------------- | ------------------------------------- |
| Container health         | `docker inspect new-api --format '{{.State.Health.Status}}'`   | `healthy`                             |
| Gateway answers over TLS | `curl -s -o /dev/null -w '%{http_code}' https://techtales.ai/` | `200`                                 |
| Loopback publish         | `ss -tlnp \| grep 3000`                                        | one listener on `127.0.0.1` only      |
| Replication (sidecar)    | `docker logs new-api-litestream --since 1h`                    | replicate/checkpoint lines, no errors |
