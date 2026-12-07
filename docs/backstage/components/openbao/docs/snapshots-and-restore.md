# Snapshots and restore

## Daily snapshots

A CronJob (`openbao/snapshots/`, HelmRelease `openbao-snapshots`) saves a raft
snapshot every day at 06:00 Europe/Vienna. The job:

1. Logs in with the Kubernetes auth backend (`auth/utility`, role
   `openbao-snapshots`) using the pod service account token.
2. Runs `bao operator raft snapshot save`.
3. Uploads the snapshot to a Google Cloud Storage bucket. The Google service
   account JSON arrives from OpenBao itself through an ESO ClusterSecretStore.

Check the last runs:

```shell
kubectl -n secops get cronjob openbao-snapshots
kubectl -n secops get jobs -l app.kubernetes.io/name=openbao-snapshots
```

## Restore from a raft snapshot

The restore commands need operator credentials. The `kubectl-readonly` service
account cannot run `kubectl cp` or `kubectl exec`.

Prerequisites:

- A snapshot file. Either from the GCS bucket or a manual save.
- An OpenBao pod that runs but is empty or broken.

Take a fresh snapshot from a healthy node first, if one exists:

```shell
kubectl exec openbao-0 -n secops -- bao operator raft snapshot save /tmp/openbao.snap
kubectl cp secops/openbao-0:/tmp/openbao.snap ./openbao.snap
```

Copy the snapshot into the pod:

```shell
kubectl cp openbao.snap secops/openbao-0:/openbao/raft.snap
```

Exec into the pod:

```shell
kubectl exec -it openbao-0 -n secops -- /bin/sh
```

Inside the pod, initialize the node. The static seal auto-unseals it:

```shell
bao operator init
export BAO_TOKEN=<Initial Root Token from the output>
```

Restore the snapshot:

```shell
bao operator raft snapshot restore -force /openbao/raft.snap
```

Verify:

```shell
bao status
# expected: Seal Type static, Initialized true, Sealed false
```

Note: the restore replaces the data of the node. A restore into an existing raft
cluster needs care. For a single-replica cluster, stop the workload consumers
first, so External Secrets does not read stale data.
