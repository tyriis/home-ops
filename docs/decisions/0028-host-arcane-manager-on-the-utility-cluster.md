---
status: accepted
date: 2026-11-28
decision-makers: [tyriis]
---

# Host the Arcane manager on the utility cluster

## Context and Problem Statement

The Arcane manager (`ghcr.io/getarcaneapp/manager`) runs as a doco-cd stack
on `bifrost`, keeping all state in a SQLite file on a Docker volume and
mounting the host Docker socket. The pending v2-to-v3 bump (PR #11931) would
migrate that volume in place through Goose, with no volume backup in the
doco-cd lane and no Flux review or rollback on the stack itself. Bifrost is
also a legacy appliance OS slated for replacement by the NixOS pilot
`bifrostix` (ADR-0026). Where should the manager run, on what state store,
and with which login path? Scope: the manager's host, state store, and
authentication only. This decision does not change the edge agents on the
Docker hosts. ADR-0024 gives them the doco-cd supervisor role.

## Decision Drivers

- The state needs a real recovery story: a revert of a failed upgrade must be
  a replay, not a forensic volume rescue.
- Manager config and image changes should go through Flux, like the rest of
  the fleet's state.
- The bifrost sunset must not carry the manager's hand-written host state
  onto its NixOS successor.
- Login should ride the existing Pocket ID SSO, without breaking the
  agent-to-manager tunnel endpoint.

## Considered Options

- Stay on bifrost and bump v2 to v3 in place (PR #11931 as filed)
- Carry the same compose stack to bifrostix on merge of the NixOS pilot
- Flux-managed app on the utility cluster, Postgres via CloudNativePG,
  Arcane-native OIDC against Pocket ID (PR #12241)

## Decision Outcome

Chosen option: "Flux-managed app on the utility cluster", because it is the
only option that satisfies both the recovery driver (barman-backuped
Postgres instead of a one-way SQLite migration) and the GitOps driver, and
it removes the manager from the bifrost sunset instead of migrating it.

Implementation, as landed in PR #12241: an app-template HelmRelease runs in
`kubernetes/utility/apps/arcane-system/arcane/`, a dedicated `arcane-system`
namespace matching the repo's product namespaces, behind the Envoy Gateway
HTTPRoute `arcane.techtales.io`. The manager sets
`ARCANE_LOCAL_DOCKER_ENABLED=false`, upstream since v3.2.0, because it
drives no local Docker. Every managed host is an edge agent that
dials out. `ARCANE_DATABASE_URL` points at a dedicated CNPG cluster
`arcane-db`. barman-cloud archives WAL continuously, and nightly backups
land in the shared `cnpg` bucket. OIDC runs through `ARCANE_OIDC_*`, with
the client issued declaratively through `techtales-io/terraform-pocket-id`.
A volsync PVC keeps only the git work dir and uploads.
The tunnel route is gRPC-ready at merge: a `Backend` with
`appProtocols: gateway.envoyproxy.io/h2c` fronts the `application/grpc`
POSTs on `/api/tunnel/connect`, while websocket and the UI keep the plain
Service — the split issue #11139 proved on Traefik. A `BackendTrafficPolicy`
clears the stream-idle timeout that would drop quiet tunnels.

### Consequences

- Good, because recovery is a replayed barman backup (WAL gives
  point-in-time) shared with the other CNPG databases, not a per-host volume
  copy.
- Good, because image, env and route changes gain Flux review, drift
  detection and revert.
- Good, because bifrost can retire under ADR-0026 with one stack less to
  re-home.
- Neutral, because "Update All" in the UI no longer upgrades the manager
  itself. Renovate PRs delivered every manager image on bifrost, never that
  button. A manager upgrading itself through its own UI repeats the
  circularity ADR-0024 rejected for doco-cd.
- Neutral, because the open end is the agent env, not the gateway. The
  cut-over PR sets agents to `auto`: gRPC first, websocket as fallback.
- Neutral, because Arcane's built-in system-backup feature does not work in
  socket-less mode. Nobody used it on bifrost, and the CNPG chain covers
  state recovery.
- Neutral, because a seventh CNPG cluster adds one more instance to run and
  back up — offset by reusing the existing operator, bucket and alerts.

### Confirmation

After each manager change, the PR's verification table applies: pods Ready
with zero restarts under the `./arcane health` exec probe, both
ExternalSecrets `SecretSynced`, HTTPRoute Accepted and ResolvedRefs under
`.status.parents`, the login page and `/login/backup` answering 200, an OIDC
sign-in round-tripping through `id.techtales.io`, and one barman backup
present under `s3://cnpg/utility/arcane`. After the agent cut-over, each
agent tunnel reports `transport=grpc` (acceptance bar: issue #11139).

## More Information

- PR #12241 (implementation), PRs #11931 and #11930 (superseded in-place
  bumps), ADR-0024 (amended, not superseded), ADR-0026 (bifrostix),
  ADR-0014 (the CNPG-on-utility precedent).
- Keep OIDC inside Arcane, not at the gateway: a gateway-level gate would
  also capture `/api/tunnel/connect`, which agents cannot answer with an
  OIDC challenge.
- Flip `status: proposed` to `accepted` when PR #12241 merges.
