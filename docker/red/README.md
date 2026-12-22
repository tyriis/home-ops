# red

LAN-only Docker host: GPU workstation (`red.tyriis.dev`, NVIDIA RTX 2060 Super 8 GB) running local
LLM/image tooling and an Arcane edge agent. GitOps via doco-cd with `TARGET=red`
(`docker/.doco-cd.red.yaml`).

## Services

| Service             | Hostname                   | Backend (container port)        | Direct host port |
| ------------------- | -------------------------- | ------------------------------- | ---------------- |
| inference           | `inference.red.tyriis.dev` | host process `172.17.0.1:18020` | —                |
| comfyui             | `comfyui.red.tyriis.dev`   | `comfyui-nvidia:8188`           | —                |
| comfyui-gallery     | `gallery.red.tyriis.dev`   | `comfyui-gallery:8189`          | —                |
| node-exporter       | not proxied                | host net `:9100`                | `127.0.0.1:9100` |
| smartctl-exporter   | not proxied                | `:9633`                         | `127.0.0.1:9633` |
| nvidia-gpu-exporter | not proxied                | `:9835`                         | `127.0.0.1:9835` |
| busybox-enc         | —                          | SOPS decrypt smoke test         | —                |
| arcane-agent        | —                          | outbound edge poll to bifrost   | —                |

Traefik terminates TLS for the proxied services and redirects HTTP to HTTPS. It obtains
wildcard certificates (`tyriis.dev` + `*.tyriis.dev` and `red.tyriis.dev` + `*.red.tyriis.dev`)
from Let's Encrypt via the Cloudflare DNS-01 challenge — one-level wildcards do not cover
sub-tiers, hence the second pair. During the hostname migration routers match old and new names
(`Host(<new>) || Host(<old>)`). The old halves retire after consumers verify. The shared
Traefik definition lives in `docker/deploy/traefik/compose.yaml`. The red instance is an include
shim that overrides the static `command:` and `volumes:` (see `docker/red/traefik/compose.yaml`).

`inference.red.tyriis.dev` is a file-provider route (`docker/red/traefik/dynamic/inference.yaml`)
to a host process on port `18020`, not a container: the backend must bind red's docker0 gateway
(`172.17.0.1:18020`), never `127.0.0.1` — a container cannot reach the host loopback. Paths pass
through unchanged, so an OpenAI client points at `https://inference.red.tyriis.dev/v1`. The
route replaces the former `hyperqwen` name.

doco-cd keeps `comfyui` at `scale: 0` — containers are absent, and the host keeps named volumes
(`prune_images: false` on the `.doco-cd.red.yaml` entry). Raise to `scale: 1` to re-enable.

**Metrics are intentionally not proxied.** Every exporter publishes on loopback only and is
scraped by this host's own `vmagent`, which remote-writes to the central store — hosts never
accept inbound scrape traffic. `node-exporter` needs `network_mode: host` for correct
`netdev`/`netstat`/`sockstat` metrics (`/proc/net` is netns-scoped) but still binds
`127.0.0.1:9100`.

## First deploy

1. UniFi DNS records live in Terraform (`techtales-io/terraform-unifi`, `data/dns-records/`): A `red.tyriis.dev` → `192.168.30.20` plus CNAMEs for `inference`/`comfyui`/`gallery` `.red.tyriis.dev`. Apply there, never in the UniFi UI.
2. Put the real Cloudflare token (Zone:DNS:Edit on the `tyriis.dev` zone) into the encrypted file: `sops docker/red/traefik/sops.env`, replace `CF_DNS_API_TOKEN=REPLACE_ME`.
3. Ensure `ACME_EMAIL` and `TLS_HOST_DOMAIN` are set in `docker/red/traefik/.env`.
4. Ensure red's doco-cd has the red age key (`SOPS_AGE_KEY_FILE`) so `sops.env` decrypts.
5. Let doco-cd apply `docker/.doco-cd.red.yaml` (Traefik first).

Verify: `curl -sI https://comfyui.red.tyriis.dev` serves a valid `*.red.tyriis.dev` certificate,
HTTP redirects to HTTPS, and no proxied service publishes host ports (Traefik reaches all
containers over the `apps` network).

## Notes

- TLS provides transport security. `comfyui` and `gallery` have no login of their own. They are
  LAN-only via private-IP DNS. Do not port-forward them.
- Per-service layout follows the bifrost pattern: a real thin `compose.yaml` include shim plus the
  host's `.env`/`sops.env`. The layout avoids symlinks (doco-cd redeploy-hash churn and
  path-escape false positives).
- `ollama` and `unsloth` (Studio/Jupyter) left the fleet on 2026-12-09. Their DNS records retire with
  the old hostname set. Leftover named volumes/images on red need a one-time
  `docker compose down --volumes` / image prune, run on the host.
