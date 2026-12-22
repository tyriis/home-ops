# Unseal

## How the static seal works

- `seal "static"` is a built-in Auto Unseal. It reads one 32-byte key from the
  environment variable `STATIC_UNSEAL_KEY`.
- The Helm chart injects the variable from the Kubernetes Secret
  `openbao-unseal-key`. See [architecture](architecture.md) for the delivery
  chain.
- OpenBao auto-unseals on every start. There is no sidecar, CronJob, or
  `postStart` hook.
- The key loads at start. A key change needs a pod restart.
- `current_key_id` is permanent for a given key. Do not change it while the key
  stays the same. A rotation adds a new key id and keeps the old key.

## Checks

Two access levels apply. The `kubectl-readonly` service account can read the
Flux and ESO objects. It cannot run `kubectl exec` or `kubectl get secret`. The
built-in `view` ClusterRole excludes Secrets and `pods/exec`. Commands marked
**operator** need elevated credentials.

Status of the server (**operator**, needs `pods/exec`):

```shell
kubectl -n secops exec openbao-0 -- bao status
```

Expected output in normal operation: `Seal Type static`, `Initialized true`,
`Sealed false`.

Health of the key delivery (readonly):

```shell
kubectl -n secops get secretstore gcpsm-backend
kubectl -n secops get externalsecret openbao-unseal-key
```

Expected: the store reports `Valid`. The ExternalSecret reports
`SecretSynced`.

The synced Secret must decode to 32 bytes (**operator**, needs secret `get`):

```shell
kubectl -n secops get secret openbao-unseal-key -o jsonpath='{.data.key}' \
  | base64 -d | base64 -d | wc -c
```

Expected: `32`.

## Recovery keys

Under a static seal, `bao operator init` returns recovery keys, not unseal
shares. Recovery keys are for recovery operations only, for example a seal
migration.

**Critical**: recovery keys cannot decrypt the master key. Only the static key
can unseal the barrier. If the static key is lost, the cluster is
unrecoverable. Keep an offline backup of the static key in a secure location.
Do not store the key or its backup location in this repository.

## Pitfall: seal-migration mode

OpenBao enters seal-migration mode when the config contains a seal block with
`disabled = "true"`. In this mode OpenBao does not auto-unseal, even after the
OpenBao records the migration. The node then comes up sealed on every restart.

Rule: never leave a disabled seal block in the config. Remove the old seal
block completely once the migration completes.

Evidence from the last migration: the startup log said `entering seal
migration mode. Vault will not automatically unseal even if using an
autoseal`. Removing the old block fixed the auto-unseal.

## Pitfall: pod starts sealed

If the pod comes up sealed after a restart, check in this order:

1. The ExternalSecret status. The Secret must exist before the pod starts. The Flux `openbao` Kustomization depends on `openbao-unseal` for this.
2. The `gcpsm-backend` store status. A broken store means no key sync.
3. The pod environment. The variable `STATIC_UNSEAL_KEY` must be present.
