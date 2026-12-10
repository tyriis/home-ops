---
status: accepted
date: 2026-12-09
decision-makers: [tyriis]
---

# Adopt usecase-scoped hostname tiers for docker-lane LAN names

## Context and Problem Statement

Flat `*.tyriis.dev` names (`comfyui.tyriis.dev`, `jarvis-a2a.tyriis.dev`) did not say which
host served a service, so a name alone could not identify its lane host or backend. Renames
(`hyperqwen` → `inference`) and retirements (ollama, unsloth, jupyter) accumulated over time,
and wildcard certificates cover only one level: `*.tyriis.dev` does not cover `svc.red.tyriis.dev`.

## Decision

Every surviving docker-lane service on jarvis gets `<usecase>.jarvis.tyriis.dev`, every one on
red gets `<usecase>.red.tyriis.dev`. Each host keeps one anchor record (`jarvis.tyriis.dev`,
`red.tyriis.dev`), and usecase names CNAME to it. Terraform manages DNS records in
`techtales-io/terraform-unifi` (`data/dns-records/`), never the UniFi UI. Each host's Traefik
shim carries a dual wildcard pair (`*.tyriis.dev` + `*.<host>.tyriis.dev`) during migration.
A genuinely new tier needs its own wildcard entry (Let's Encrypt rate-limits per registered
domain per week, so issue each once).

Hostname migrations run additive: new names and legacy dual-host routers coexist, Traefik
access-log silence on `*-legacy` routers grants permission to retire, then delete the DNS
records last. The full procedure and phase status live in
`docs/superpowers/plans/2026-12-10-tyriis-dev-hostname-migration.md`. The operational playbook
lives in skills `unifi-dns-records` and `home-ops-docker-lane-traefik`.

## Consequences

- A hostname identifies its host and usecase without lookup. Dead endpoints stay deleted
  rather than revived under a flat name.
- Consumer cutover must cover self-published URLs (A2A agent cards, webhook URLs) — they keep
  advertising the old name until the owning service restarts.
- The team must `terraform import` UI-created records before destroy. Orphans poison every
  future drift diff.
- ADR 0011 (ollama API-key gate) now carries status: superseded. The endpoint no longer exists.
