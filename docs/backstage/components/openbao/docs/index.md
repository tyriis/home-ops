# SecOps - OpenBao

OpenBao is a secrets and encryption management system. It is a fork of HashiCorp
Vault. It runs in the `secops` namespace of the utility cluster.

The cluster uses the OpenBao `static` Auto Unseal. OpenBao reads the unseal key
from an environment variable at start. Normal operation needs no manual unseal.
operation. See [unseal](unseal.md) for details.

## Facts

| Item       | Value                                      |
| ---------- | ------------------------------------------ |
| Namespace  | `secops`                                   |
| Chart      | `openbao` (Flux HelmRelease)               |
| HA mode    | Raft, 1 replica                            |
| Seal       | `static`, key from `STATIC_UNSEAL_KEY`     |
| Key source | Google Secret Manager, delivered by ESO    |
| Snapshots  | Daily raft snapshot CronJob, stored in GCS |

## Pages

- [Architecture](architecture.md) — components and the key delivery chain.
- [Unseal](unseal.md) — how the static seal works, checks, and pitfalls.
- [Snapshots and restore](snapshots-and-restore.md) — backup CronJob and restore runbook.
- [Terraform auth backends](terraform-auth.md) — Kubernetes auth backend values for Terraform.

## Flux definitions

The manifests live in
`kubernetes/utility/apps/secops/openbao/`. The Flux `Kustomization` order is:

```text
external-secrets-stores -> openbao-unseal -> openbao
```

`openbao-unseal` creates the key Secret before `openbao` starts.

## Official documentation

- OpenBao: <https://openbao.org/docs/>
- Static seal: <https://openbao.org/docs/configuration/seal/static/>
- OpenBao Helm chart: <https://github.com/openbao/openbao-helm>
