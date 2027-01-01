# minio-nas

## Overview

minio-nas is the S3-compatible object store for the clusters on the `nas` host. It runs the
`pgsty/silo` image as a doco-cd compose stack. The service stores objects under `/mnt/tank/minio`
on the encrypted `tank` pool.

## Deployment

- Host shim: `docker/nas/minio/compose.yaml` includes `docker/deploy/minio/compose.yaml`.
- Shared compose: `docker/deploy/minio/compose.yaml` with digest-pinned image and Renovate pin.
- Registration: `docker/.doco-cd.nas.yaml` (`name: minio`, `env_files: [.env]`).
- Host env: `docker/nas/minio/.env` sets `TARGET=nas`, `DATA_PATH=/mnt/tank/minio`, `USER_ID=3000`, and `GROUP_ID=3000`.
- Secrets: `docker/nas/minio/sops.env` is age-encrypted for the nas recipient.

## Exposure

Traefik on `nas` uses the file provider in `docker/nas/traefik/dynamic/nas.yaml`. It serves the S3
API at [https://s3.techtales.io](https://s3.techtales.io) and the console at
[https://minio.techtales.io](https://minio.techtales.io) with the Cloudflare DNS-01 wildcard
certificate. The service publishes port 9000 (API) and port 9001 (console) on `0.0.0.0` on the LAN.
Unauthenticated requests to the S3 API return 403.

## Consumers

CloudNativePG, VolSync, pocket-id litestream, Atlantis state, and VictoriaLogs read this endpoint.

## Metrics

Metrics v3 is served on the API listener at `/minio/metrics/v3`. The host vmagent scrapes it as job
`minio` with a minted JWT. The mint recipe for the `admin:Prometheus` user and token lives in
`docker/deploy/minio/README.md`. The token lives in `docker/nas/vmagent/sops.env` as
`MINIO_METRICS_TOKEN`.

## Verify live state

| Probe            | Command                                                               | Expect                |
| ---------------- | --------------------------------------------------------------------- | --------------------- |
| Console URL      | `curl -sk -o /dev/null -w '%{http_code}' https://minio.techtales.io/` | `200`                 |
| S3 API URL       | `curl -sk -o /dev/null -w '%{http_code}' https://s3.techtales.io/`    | `403` (auth enforced) |
| Container health | `docker inspect minio --format '{{.State.Health.Status}}'`            | `healthy`             |
| Central metrics  | Query `up{job="minio",host="nas"}` on the central store               | `1`                   |
