---
status: superseded
date: 2026-09-05
decision-makers: [tyriis]
---

# Run olah on TrueNAS as the Hugging Face model cache

> **Superseded by ADR 0031** ([Replace TrueNAS with a NixOS ZFS NAS host](0031-replace-truenas-with-nixos-zfs-nas.md)). olah is retired, its data is wiped, and the stack was never ported to the new `nas` host.

## Context and Problem Statement

The two inference systems have 1 TB local NVMe each. The cluster also runs experiments with a rotating set of large LLM checkpoints (Qwen/DeepSeek/GLM class). These checkpoints range from tens to hundreds of GB per repo.
The local NVMe fills regularly. Freeing space requires local deletion, and a later test then needs a full re-download from huggingface.co.
That path is slow over the uplink and rate-limited. It also wastes bytes that we already fetched once.

We need a LAN-resident Hugging Face pull-through cache. Unmodified HF tooling (`hf` CLI / `huggingface_hub`, `transformers`, vLLM, TEI) must reach it by setting `HF_ENDPOINT` alone.
It must handle the modern HF delivery stack (LFS plus the Xet CAS protocol). It must support gated repositories via client-token pass-through.
It must accept cache wipes as a normal operating mode, because model bytes are disposable data.

Protocol research (Aug–Sep 2026) established that the HF Hub is not OCI-distribution-compatible. OCI registries therefore cannot pull-through it.
Dragonfly's `hf://` backend also cannot serve native HF clients.
A source-level review found `olah` as the only actively maintained open-source mirror that is a durable cache, `HF_ENDPOINT`-compatible, Xet-aware, and fail-closed for gated repos at once.
ADR-0004 established TrueNAS + doco-cd as the home for NAS-resident container services.

## Decision Drivers

- Native `HF_ENDPOINT` compatibility with zero client changes beyond an env var
- Durable on-demand pull-through caching so un-prefetched models "just work"
- Transparent handling of LFS and Xet delivery with no client-side workarounds
- Gated or licensed models usable without server-side HF credentials
- Alignment with ADR-0004: NAS-resident services run as native docker-compose under doco-cd
- Bytes live on ZFS with checksums, scrub, and snapshots. The cache is disposable by design.
- Homelab throughput reality: 4×8 TB RAIDZ2 sequential read and dual-2.5GbE inference links, not 10GbE

## Considered Options

- olah as native docker-compose service on TrueNAS via doco-cd
- olah as in-cluster workload with NFS-backed cache
- olah as TrueNAS catalog/custom app
- hugrs as NAS-side HF mirror
- kkRepo `huggingface-proxy` repository type
- Dragonfly (d7y.io) with `hf://` backend
- zot/Harbor OCI route (package models as OCI artifacts)
- Warmer Job only into shared PVC with `HF_HUB_OFFLINE=1`

## Decision Outcome

Chosen option: **olah as native docker-compose service on TrueNAS via doco-cd**.
It is the only evaluated option that is `HF_ENDPOINT`-native, a durable pull-through cache, Xet-aware, and gated-capable. It needs zero server-side credentials and is a natural citizen of the ADR-0004 doco-cd/TrueNAS lane.

Concrete parameters:

- Deployed as `docker/deploy/olah/` shared compose plus symlinked `docker/truenas/olah/` instance, following the doco-cd layout of ADR-0004.
- Image pinned: `xiahan2019/olah:0.5.1`. The shipped compose example references a stale typo tag `lastet`. Use exactly one olah instance, because it refuses multiple writers over one cache.
- Cache on a dedicated ZFS dataset (`recordsize=1M`, `atime=off`, default `lz4`) with a **5 TB** quota. Set olah `cache-size-limit = "4TB"`, `cache-clean-strategy = "LARGE_FIRST"`, and `cache-compression = "none"`.
- Container hardened: non-root uid/gid 3002, `cap_drop: [ALL]`, `no-new-privileges`, and read-only rootfs. The only writable locations are the cache dataset mount plus tmpfs for logs and the image's declared `/data/mirrors` volume path.
- Exposed as `https://hf.techtales.io` through the existing Nginx Proxy Manager on the NAS (Let's Encrypt via NPM). Set `proxy_buffering off` and extended read timeouts for multi-GB streams. olah listens on plain HTTP on the NAS.
- Clients set `HF_ENDPOINT=https://hf.techtales.io` and supply their own `HF_TOKEN`. olah forwards
  it upstream and caches gated content per token. That decision is client-side entitlement.
  License acceptance for gated models stays tied to the token account.
- v1 is deliberately minimal: pure on-demand pull-through with no pre-warm or maintenance jobs. mtime-based LRU eviction is accepted. A warmer CronJob and signed pinned-commit manifests are recorded as known future extensions.

### Consequences

- Good, because wipe-and-re-pull on the inference systems is bounded by the LAN, not by
  huggingface.co. The 2.5GbE links give ~250–280 MB/s per flow, and RAIDZ2 sequential ceiling is
  ~400–600 MB/s. A 200 GB re-pull takes minutes, not an uplink-bound slog.
- Good, because clients stay unmodified. `hf download`, `transformers`, vLLM, and TEI all work via one env var. Datasets and Spaces are mirrored too.
- Good, because no HF credential rests on the NAS. Gated downloads use client-token pass-through, and olah's visibility cache is per-token and fail-closed (source-level review).
- Good, because it stays in the ADR-0004 GitOps lane. Its open consequence ("certificate handling outside Kubernetes") is already solved here by NPM plus existing DNS records.
- Good, because corruption handling is layered. ZFS checksums and scrub detect and heal bit-rot. olah CRC32-verifies every 1 MiB chunk on serve and drops-and-refetches bad blocks.
- Neutral, because olah is invisible to the Flux/Renovate in-cluster view. Image bumps ride the existing `docker/` Renovate flow.
- Bad, because olah is a young v0.x project (277 stars, weekly churn). Cache directories are disposable across upgrades, so upgrades cost a re-warm. Version or CRC mismatch wipes entries, and the tag is pinned to control this.
- Bad, because there is no pinning API. A churn of one-off models can evict a favorite, which then pays a cold re-fetch. A later warmer extension mitigates this.
- Bad, because the first fetch of an unknown model still runs at HF speed. Concurrent large pulls share one RAIDZ2 pool and the NAS uplink.
- Bad, because dataset provisioning, the NPM proxy host, and the DNS record remain manual NAS-side steps outside GitOps (consistent with the ADR-0004 boundary).

### Confirmation

- Acceptance test: run `HF_ENDPOINT=https://hf.techtales.io hf download <public repo>` twice. The second pull completes at LAN speed with no NAS egress. olah's block store grew only after the first pull.
- Gated test: download of a gated repo succeeds with a token that holds the grant. The server refuses anonymous clients.
- Deployment evidence: doco-cd reconciles `docker/truenas/olah` on the NAS (`docker compose ps`, doco-cd logs).

## Pros and Cons of the Options

### olah as native docker-compose service on TrueNAS (doco-cd)

- Good, because all four capability drivers are native: `HF_ENDPOINT` drop-in, durable block-level pull-through cache, server-side Xet/LFS handling, and gated token pass-through with fail-closed visibility.
- Good, because the cache is a plain ZFS dataset. Scrub, snapshots, quota, and disposal all work with existing NAS muscle.
- Neutral, because it is a single-process FastAPI service. It is right-sized for homelab links, not datacenter throughput.
- Bad, because v0.x churn means no on-disk format stability between releases (upgrade = re-warm) and a small community.
- Bad, because there is no admin UI, ACLs, or per-repo pinning. Cache policy is the config file.

### olah as in-cluster workload with NFS-backed cache

- Good, because Flux, in-cluster DNS, and cert-manager would manage everything.
- Neutral, because olah is NFS-safe by design (dedicated `meta.lock` sidecar and vestigial container-local SQLite index). It works fine on NFS.
- Bad, because single-writer discipline then depends on a `Recreate` deployment strategy. Every byte also traverses the LAN twice (NAS→node→client).
- Bad, because it re-entangles a NAS-resident dataset with cluster lifecycle, the exact lesson ADR-0004 retired.

### olah as TrueNAS catalog/custom app

- Good, because byte-level behavior is identical to the chosen option and the NAS UI manages the container.
- Bad, because it sits outside the doco-cd GitOps lane. There is no catalog entry, and the vendor compose example ships the stale typo tag. Custom-app YAML would be hand-tended.

### hugrs (Rust HF mirror)

- Good, because its content-addressed 4 MiB chunks give cross-file dedup and compression. Disk economics for multi-revision hoarding are better.
- Neutral, because an S3 (MinIO) backend is available. A MinIO endpoint on the same HDD pool adds a per-object tax on ~50,000 chunk reads per big model. That path is strictly slower on this hardware.
- Bad, because it is 5 stars / single-maintainer, and its SQLite index runs in WAL mode (unusable on network filesystems). That forces local-disk metadata. Its behavior for Xet-backed repos with `hf_xet` clients is untested.

### kkRepo huggingface-proxy repository type

- Good, because it is a Nexus-class artifact manager with ACLs, S3-compatible blob store, cleanup policies, documented three-way integrity verification, and first-class gated support.
- Neutral, because it is a Java service. That is fine for a homelab, heavier than a single Python container, and doubles as a Docker/PyPI/npm proxy if wanted.
- Bad, because the HF proxy covers models only (no datasets/spaces). Gated access needs one upstream bearer token stored server-side at rest, versus olah holding no credentials at all.

### Dragonfly (d7y.io) with hf:// backend

- Good, because it is CNCF-graduated, the `hf://` backend is real (models/datasets/Spaces, revision pinning, gated tokens), and it also accelerates OCI image distribution with cross-registry blob dedup.
- Neutral, because at two inference systems on a LAN the P2P fan-out benefit is negligible.
- Bad, because it cannot serve native HF clients. Access requires explicit `dfget` calls, and output is not the `HF_HOME` cache format (invisible to `HF_HUB_OFFLINE`). `hf://` is not wired into preheat, so there is no warm without a pod.
- Bad, because seed-peer retention is TTL-only with no pinning. The client is a weekly-churning Rust project with thin HF docs, and at evaluation time the client origin HTTPS used a no-verify TLS mode.

### zot/Harbor OCI route

- Good, because OCI artifacts plus registry digests and later cosign/notation signing give the strongest immutability and provenance story. That is the right store of record for production-served models.
- Bad, because huggingface.co does not speak the OCI distribution API, so zot cannot pull-through HF at all. Every model revision must be re-packaged (modctl/KitOps/AIKit), which inverts the "experiments just work" requirement.

### Warmer Job only + HF_HUB_OFFLINE

- Good, because it is a near-zero component setup. One CronJob warms a shared PVC (the llm-d / vLLM production-stack pattern), and Flux handles the full GitOps lifecycle.
- Bad, because an un-prefetched model is a hard failure, not an on-demand fetch. It rejects the very ergonomics this decision needs. A warmer remains a complement for offline-pinned serving, not the cache.

## More Information

- olah (pinned v0.5.1): <https://github.com/vtuber-plan/olah>
- doco-cd: <https://github.com/kimdre/doco-cd>
- ADR-0004 (TrueNAS + doco-cd boundary this ADR extends)
- Xet/CAS protocol background and `HF_ENDPOINT` scope: <https://huggingface.co/docs/huggingface_hub/en/guides/manage-cache>, <https://huggingface.co/docs/hub/en/xet/using-xet-storage>
