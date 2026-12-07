# Architecture

## Components

| Component             | Location                                              | Purpose                                       |
| --------------------- | ----------------------------------------------------- | --------------------------------------------- |
| OpenBao server        | `openbao/app/` (HelmRelease)                          | Secrets engine, Raft storage                  |
| Unseal ExternalSecret | `openbao/unseal/`                                     | Syncs the static key into a Kubernetes Secret |
| gcpsm SecretStore     | `external-secrets/stores/`                            | ESO access to Google Secret Manager           |
| gcpsm credentials     | `external-secrets/stores/gcpsm-credentials.sops.yaml` | SOPS-encrypted service account for ESO        |
| Snapshot CronJob      | `openbao/snapshots/`                                  | Daily raft snapshot to GCS                    |

## Unseal key delivery chain

```text
Google Secret Manager (secret: openbao-unseal-key)
  -> ESO SecretStore gcpsm-backend (namespace secops)
    -> ExternalSecret openbao-unseal-key
      -> Kubernetes Secret openbao-unseal-key (key: key)
        -> HelmRelease openbao: server.extraSecretEnvironmentVars
          -> env STATIC_UNSEAL_KEY in the openbao-0 pod
            -> config: seal "static" { current_key = "env://STATIC_UNSEAL_KEY" }
```

The GSM payload is a JSON object with one field: `{"key":"<base64>"}`. The
base64 value decodes to 32 bytes. The ESO `extract` maps the JSON field `key`
to the Kubernetes Secret key `key`.

## Access model

- ESO reads the key with a dedicated Google service account. The account has
  `roles/secretmanager.secretAccessor` on the one secret. It has no other
  access.
- The service account JSON is stored in the repository with SOPS. Flux
  decrypts it in-cluster. The `external-secrets-stores` Kustomization carries
  the label `sops.flux.home.arpa/enabled: "true"` for this.
- The static key never lives in the repository. Only the operator uploads a
  key version to GSM.

## Consequences

- The key loads at pod start. A key change needs a pod restart.
- If ESO cannot sync the Secret, the pod starts sealed. Check the
  ExternalSecret status first in that case.
- The key is critical. Recovery keys cannot decrypt the barrier. See
  [unseal](unseal.md).
