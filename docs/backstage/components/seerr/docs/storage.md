# Storage

No app data writes to node disk. Data lives on the Ceph config PVC, the NAS, or in RAM.

## Config PVC (Ceph, persistent)

| Path          | Content                          |
| ------------- | -------------------------------- |
| `/app/config` | Certificates and local settings. |

VolSync replicates the PVC to MinIO (`backup-system`).

## Media (NFS)

The manifest mounts the NAS share `nas.techtales.io:/mnt/tank/media` read-only at `/media`.

## RAM (tmpfs, volatile)

| Path               | sizeLimit | Content                                              |
| ------------------ | --------- | ---------------------------------------------------- |
| `/app/config/logs` | 16Mi      | Winston log files. Daily rotation, gzipped archives. |
| `/tmp`             | 16Mi      | Temp files. Mounted by the chart default             |
