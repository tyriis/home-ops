# minecraft-client-mod-tags

Kustomize component that supplies a shared tag-stub datapack for Minecraft Java Edition 26.4 clients.

The component creates one ConfigMap per app (`${APP}-client-mod-tags`) and mounts each file with `subPath` under `/client-mod-tags`.
It sets `DATAPACKS=/client-mod-tags`, so the itzg start script copies the datapack to `/data/$LEVEL/datapacks/client-mod-tags` on every start.

## Variables

| Variable | Required | Default | Description                                                     |
| -------- | -------- | ------- | --------------------------------------------------------------- |
| `APP`    | ✅       | —       | Application name. Used for the ConfigMap and HelmRelease names. |

## Usage

Add the component to the app `kustomization.yaml`. In a lobby, list it after `../../../../../components/minecraft`:

```yaml
components:
  - ../../../../../components/minecraft
  - ../../../../../components/minecraft-client-mod-tags
```

## Add a Tag for a Client Mod

1. Add the JSON file under `datapack/data/<namespace>/tags/<registry>/`.
2. Add one key to the `files` list in `kustomization.yaml`. The key format is `<namespace>-<registry>-<path with / replaced by ->.json`. For example, `data/farmersdelight/tags/block/mineable/knife.json` uses the key `farmersdelight-block-mineable-knife.json`.
3. Add one `globalMounts` entry to `helm-release.patch.yaml` under `persistence.client-mod-tags` with the same key as `subPath`.

## Constraints

- Stub tags must never set `"replace": true`. Tags merge by union, and `"replace": true` deletes the real mod tag on servers that have the mod.
- A removed tag file stays on the PVC until an operator deletes it. `cp -r` and the `REMOVE_OLD_DATAPACKS` default (`false`) do not delete old files.

## Local Docker Test

Run a Paper server with the component datapack:

```bash
docker run --rm -it \
  -e EULA=TRUE \
  -e TYPE=PAPER \
  -e VERSION=26.4.1 \
  -e DATAPACKS=/client-mod-tags \
  -p 25565:25565 \
  -v "$PWD/kubernetes/components/minecraft-client-mod-tags/datapack:/client-mod-tags:ro" \
  ghcr.io/itzg/minecraft-server:2026.12.1@sha256:d71916ce6996a920963e385a9b48fb1888a96ca1c430e9a2290404f094d234c1
```

Expected result: `datapack list enabled` in the server console shows `file/client-mod-tags`, and a 26.4.1 client with Farmer's Delight Refabricated joins `localhost:25565` without a `Missing tag` error.

Negative control: run the same command without `-e DATAPACKS=/client-mod-tags`. The client must fail with `Missing tag`.
