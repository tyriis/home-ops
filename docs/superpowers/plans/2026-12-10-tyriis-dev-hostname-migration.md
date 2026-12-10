# tyriis.dev hostname migration — usecase-scoped tiers

> **Status 2026-12-10:** Migration essentially complete. DNS is at the final state: all eight
> legacy names NXDOMAIN, the eight usecase records resolve, 100% Terraform-managed (the user
> deleted the five UI-created records directly in the UniFi UI, no import needed). home-ops
> #12442 (merged 00:22Z) deleted the red legacy routers. Remaining: jarvis legacy routers +
> cert-domain shrink, red volume prune. ADR 0029 governs the naming convention.

Goal: every surviving service on jarvis becomes `<usecase>.jarvis.tyriis.dev`, on red
`<usecase>.red.tyriis.dev`. The migration drops ollama, unsloth and jupyter entirely (DNS +
Traefik routers + home-ops stacks). It renames `hyperqwen` to `inference`. Additive cutover:
new names and old names coexist until every consumer verifies the new name, then the migration
retires the old set. No step ever deletes something the previous step depends on.

## Final state (end of migration)

| Host          | Records                                        | Backend                                               |
| ------------- | ---------------------------------------------- | ----------------------------------------------------- |
| jarvis anchor | `jarvis.tyriis.dev` A → 192.168.30.100         | jarvis host                                           |
| jarvis        | `openchamber.jarvis.tyriis.dev` CNAME → jarvis | host proc :3000                                       |
| jarvis        | `a2a.jarvis.tyriis.dev` CNAME → jarvis         | host proc :9900                                       |
| jarvis        | `hermes.jarvis.tyriis.dev` (exists, compliant) | host proc :9119                                       |
| red anchor    | `red.tyriis.dev` A → 192.168.30.20             | red host                                              |
| red           | `inference.red.tyriis.dev` CNAME → red         | host proc 172.17.0.1:18020 (renamed hyperqwen server) |
| red           | `comfyui.red.tyriis.dev` CNAME → red           | comfyui-nvidia:8188                                   |
| red           | `gallery.red.tyriis.dev` CNAME → red           | comfyui-gallery:8189                                  |

Eight records, 100% Terraform-managed.

## Deleted outright

| Item               | Where                                                 | Notes                                                                                   |
| ------------------ | ----------------------------------------------------- | --------------------------------------------------------------------------------------- |
| ollama stack       | `docker/red/ollama/` + `.doco-cd.red.yaml` entry      | gate + model-pull logic gone. ADR 0011 superseded                                       |
| unsloth stack      | `docker/red/unsloth/` + `.doco-cd.red.yaml` entry     | Studio + Jupyter routers gone                                                           |
| shared templates   | `docker/deploy/ollama/`, `docker/deploy/unsloth/`     | delete only if no other host includes them                                              |
| DNS records        | `ollama`, `unsloth`, `hyperqwen`, later all old names | all gone by 2026-12-10. jupyter had no record                                           |
| red volume cleanup | `docker compose down --volumes` / image prune         | `.doco-cd.red.yaml` keeps volumes + images. Prune reclaims GPU models (root fs was 71%) |
| minecraft agent    | `techinik-minecraft-ai-agent` `DECISION_LLM_BASE_URL` | was `unsloth.tyriis.dev/v1` — verify dormant status or repoint                          |

## Renamed

`hyperqwen.tyriis.dev` → `inference.red.tyriis.dev`. Pure edge rename: the hyperqwen host
process keeps binding `172.17.0.1:18020` on red. Only DNS, the Traefik file-provider route
(`docker/red/traefik/dynamic/hyperqwen.yaml` → `inference.yaml`), READMEs and client base URLs
change. Consumers calling `https://hyperqwen.tyriis.dev/v1` — notably provider configs in
opencode/OpenChamber on red itself — move to the new URL.

## Name mapping (transitional)

| Current                                         | New                             | Timing                                                                          |
| ----------------------------------------------- | ------------------------------- | ------------------------------------------------------------------------------- |
| `hyperqwen.tyriis.dev`                          | `inference.red.tyriis.dev`      | record retired (#132). Red legacy router deleted (#12442)                       |
| `comfyui.tyriis.dev`                            | `comfyui.red.tyriis.dev`        | legacy router deleted (#12442). User deleted the record via UniFi UI 2026-12-10 |
| `gallery.tyriis.dev`                            | `gallery.red.tyriis.dev`        | same as comfyui                                                                 |
| `openchamber.tyriis.dev`                        | `openchamber.jarvis.tyriis.dev` | record retired (#132). Jarvis legacy router still in tree — deletion pending    |
| `jarvis-a2a.tyriis.dev`                         | `a2a.jarvis.tyriis.dev`         | record retired (#132). `a2a-legacy` router still in tree — deletion pending     |
| `ollama` / `unsloth` / `jupyter` `.tyriis.dev`  | — deleted                       | stacks out (#12438). User deleted the records via UniFi UI 2026-12-10           |
| `red-gateway.tyriis.dev`                        | `red.tyriis.dev` takes over     | user deleted the record via UniFi UI 2026-12-10                                 |
| `jarvis.tyriis.dev`, `hermes.jarvis.tyriis.dev` | unchanged                       | —                                                                               |

## Consumer inventory (grep-verified, 2026-12-09)

- **DNS truth:** `techtales-io/terraform-unifi` `data/dns-records/*.yaml`, Atlantis-applied.
  All eight surviving records are Terraform-managed: `jarvis`, `red`, `openchamber.jarvis`,
  `a2a.jarvis`, `inference.red`, `comfyui.red`, `gallery.red`, `hermes.jarvis`. The user
  deleted the five UI-created records (`comfyui`, `gallery`, `ollama`, `unsloth`,
  `red-gateway`) via the UniFi UI on 2026-12-10 — no orphans remain. `jupyter` had a router
  but no record.
- **Traefik (home-ops, doco-cd):** `docker/red/traefik/dynamic/inference.yaml`, comfyui+gallery
  labels in `docker/red/comfyui/compose.yaml`, and `docker/jarvis/traefik/dynamic/{a2a,
openchamber,hermes-web}.yaml`. Both shims carry dual wildcard pairs (`TLS_DOMAIN` +
  `TLS_HOST_DOMAIN`).
- **Monitoring:** gatus `kubernetes/main/apps/observability/gatus/app/resources/config.yaml` —
  flipped to usecase names (#12439). No ollama/unsloth/jupyter gatus entries ever existed.
- **Hermes:** `A2A_PUBLIC_URL` flipped to `https://a2a.jarvis.tyriis.dev` — the agent card
  verifies live. Peer **agentix caches our card URL** and re-fetched successfully.
- **Host scripts / UI:** `~/.local/bin/red-proximity.sh` and streamdeck `daemon.py` →
  `red.tyriis.dev`. Skills `home-ops-doco-cd`, `home-ops-docker-lane-traefik`,
  `unifi-dns-records` updated.
- **Docs:** `docker/red/README.md`, `docker/jarvis/README.md`, ADR 0011 (superseded), ADR 0029.

## Phases

**Prerequisite: bring red up** — it is usually powered off. doco-cd applies only while it polls.

### Phase 0 — Baseline (no changes) — DONE

1. Snapshot UniFi DNS (197 records, 10 tyriis.dev) + gatus state (all green).
2. `terraform plan` clean apart from known unmanaged records.
3. On red: verified that hyperqwen listens on `172.17.0.1:18020`. A grep of red's opencode/
   OpenChamber provider configs completed the consumer list.
4. A grep showed no other host includes `docker/deploy/ollama` or `docker/deploy/unsloth`.

### Phase 1 — DNS additions (terraform-unifi #131) — DONE

Add alongside, delete nothing:

- `red.tyriis.dev.yaml` — A 192.168.30.20
- `inference.red/gallery.red/comfyui.red.tyriis.dev.yaml` — CNAME → `red.tyriis.dev`
- `openchamber.jarvis/a2a.jarvis.tyriis.dev.yaml` — CNAME → `jarvis.tyriis.dev`

Verified per name: `dig @192.168.1.1 <fqdn>` resolves, and old names still resolve.
Incident: the retirement PR #132 came from a stale `origin/main` (fetch skipped) and Atlantis
applied it from the branch tip, so Terraform saw the six PR #131 records as config-missing and
destroyed them. Recovery PR #133 re-added them. Lessons recorded in the `unifi-dns-records`
skill: always branch from freshly-fetched main, and diff the controller list against the
expected set after every apply — a dig of two names is not a diff.

### Phase 2 — TLS + routers + deletions (home-ops #12438) — DONE

1. **Certs.** `*.tyriis.dev` does **not** cover `x.red.tyriis.dev` (one-level wildcards). The
   shims gained `domains[1].main=red.tyriis.dev sans=*.red.tyriis.dev` on red and
   `domains[1].main=jarvis.tyriis.dev sans=*.jarvis.tyriis.dev` on jarvis (this finally covers
   `hermes.jarvis` via wildcard instead of a per-router cert). Driven from a new `.env` var
   (`TLS_HOST_DOMAIN`), `TLS_DOMAIN` intact. Issue each new wildcard **once** — LE rate-limits
   per registered domain per week.
2. **Dual-host rules** on survivors: `Host(`comfyui.tyriis.dev`) || Host(`comfyui.red.tyriis.dev`)`,
   likewise gallery, inference (`Host(`hyperqwen.tyriis.dev`) || Host(`inference.red.tyriis.dev`)`),
   openchamber, a2a. Renamed `dynamic/hyperqwen.yaml` → `dynamic/inference.yaml`.
3. **Deletions:** `docker/red/ollama/`, `docker/red/unsloth/`, their `.doco-cd.red.yaml` entries (+ shared `docker/deploy/*` if unused per Phase 0.4). Both are `scale: 0` with containers absent — churn-free.
4. doco-cd applies per host. The user runs restarts, the agent prepares the exact commands.

Verify: new AND old URLs each `curl -sI` 200/30x. `openssl s_client` SAN shows the right tier wildcard. The ollama/unsloth/jupyter routers are absent from the Traefik dashboard.

### Phase 3 — Consumers — DONE (one row outstanding)

| Consumer                                                         | Change                                                    | Verify                                                            |
| ---------------------------------------------------------------- | --------------------------------------------------------- | ----------------------------------------------------------------- |
| gatus config (3 URLs)                                            | → new names (#12439)                                      | DONE: gatus green after one interval, 0 failing                   |
| hermes `.env` `A2A_PUBLIC_URL`                                   | → `https://a2a.jarvis.tyriis.dev`                         | DONE: agent card verifies live advertising the new URL            |
| hermes `resources/config.yaml`                                   | openchamber URL                                           | DONE                                                              |
| agentix card URL                                                 | peer re-fetches                                           | DONE: successful SendMessage from agentix                         |
| `red-proximity.sh`, streamdeck `daemon.py`                       | → `https://red.tyriis.dev`                                | DONE                                                              |
| opencode provider configs on red                                 | `hyperqwen.tyriis.dev/v1` → `inference.red.tyriis.dev/v1` | OUTSTANDING: needs red awake. One completion through the endpoint |
| minecraft agent                                                  | verify dormant status, or repoint off unsloth             | OUTSTANDING: decision call before the DNS delete                  |
| READMEs + ADR 0011 supersede banner + first-deploy docs + skills | hostname strings, service tables                          | DONE: red/jarvis READMEs, ADR 0011 superseded, skills updated     |

Note: the migration repointed the new-api inference channel on bifrost to
`inference.red.tyriis.dev` during this phase. Its brief resolution failure traced to a
negative-DNS-cache entry from the record-destruction window — not a bifrost resolver flaw —
and cleared on cache flush.

### Phase 4 — Observation window — DONE (compressed)

Old names stayed live (DNS + dual-host routers). Traefik access logs were the detector: the
`*-legacy` router audit (#12440) plus log queries showed red silent on all legacy routers —
last hit 23:36Z on 2026-12-09, zero hits after 00:00Z. A quiet log granted permission to delete.

### Phase 5 — Retirement — DNS DONE, routers partial

Done:

1. terraform-unifi #132: deleted managed files `hyperqwen`, `openchamber`, `jarvis-a2a`
   (applied. PR #133 restored the six usecase records).
2. home-ops #12442 (merged 00:22Z): deleted the red legacy routers (`inference-legacy`,
   `comfyui-legacy`, `gallery-legacy`) and corrected two comments to usecase hostnames.
3. DNS: the user deleted the five UI-created records (`comfyui`, `gallery`, `ollama`,
   `unsloth`, `red-gateway`) directly in the UniFi UI on 2026-12-10 — no terraform import
   needed. Dig verified all eight legacy names NXDOMAIN and the eight final-state records
   resolve. DNS is now 100% Terraform-managed, matching the Final-state table.

Remaining:

1. home-ops: strip the jarvis legacy routers (`a2a-legacy` in `dynamic/a2a.yaml`, the legacy
   rule in `dynamic/openchamber.yaml`). Shrink cert domains once no consumer calls an old name
   (red drops `tyriis.dev`/`*.tyriis.dev` entirely. jarvis keeps the `jarvis.tyriis.dev` tier).
2. On red (user): `docker compose down --volumes` / prune images for the dropped
   ollama+unsloth stacks — reclaims the pulled GPU models.

## Risks

- **Stale self-published URLs**: agentix's cached a2a card outlives the record — old route lives through Phase 4.
- **Cert rate limits**: exactly two new wildcard issuances, both in Phase 2. The per-router `certResolver` fallback works meanwhile but spawns single-host cert sprawl.
- **Deleting unsloth while the minecraft agent still points at it** — settle Phase 3's row first.
- **red power cycle**: everything touching red needs it awake. Batch Phase 2 apply + volume prune into one red session.
- **Unmanaged-record deletion trap**: Terraform destroy only kills managed records — import before deleting, always.

## Split

- Me: PR #1, PR #2, consumer edits, docs/skills, final audit greps.
- You: merges (Atlantis + doco-cd), red power-on, service restarts, `down --volumes` on red, signed commits per repo policy.
- Each PR = one phase = one clean revert unit.
