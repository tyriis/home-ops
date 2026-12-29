# tailscale

## overview

Tailscale provides the WireGuard mesh that connects the Docker hosts outside Kubernetes. These
hosts include the Synology DS218+ and bifrost. The NixOS `nas` host runs no tailscale stack.
Tailscale carries two jobs beyond plain node membership:

- **Subnet router** — advertise the LAN subnets so offsite tailnet clients reach them without a Kubernetes ingress in the path.
- **Exit node** — route a client's whole internet egress through a tailnet host. Both bifrost and synology advertise exit nodes.

Both roles used to belong to the retired NAS middleware app. The roles now belong to the doco-cd
stacks in `docker/synology/tailscale/` and `docker/bifrost/tailscale/`
([#8227](https://github.com/tyriis/home-ops/issues/8227)).

## deployment

One shared definition, one stack per host — the same include-shim pattern as the other doco-cd services:

- Shared compose: `docker/deploy/tailscale/compose.yaml`
- Host shims: `docker/<host>/tailscale/compose.yaml`, each includes the shared file with `project_directory: .` so relative paths resolve in the host directory
- Registration: `docker/.doco-cd.<host>.yaml` (`name: tailscale`, `working_dir`, `env_files: [.env]`)
- Image: pinned in `docker/deploy/tailscale/compose.yaml`. Renovate bumps it through `docker/`

| Host       | Host directory               | State                                 | Role                                                                      |
| ---------- | ---------------------------- | ------------------------------------- | ------------------------------------------------------------------------- |
| `synology` | `docker/synology/tailscale/` | bind `/volume1/docker/tailscale/data` | exit node, route `192.168.200.0/24`                                       |
| `bifrost`  | `docker/bifrost/tailscale/`  | named volume `tailscale_data`         | exit node, routes `192.168.1.0/24`, `192.168.30.0/24`, `192.168.100.0/24` |

`nas` has no tailscale stack (`docker/.doco-cd.nas.yaml`). bifrost advertises the LAN routes and an exit node.

Container shape, per the shared file: `network_mode: host`, `/dev/net/tun`, `privileged: false`,
`cap_drop: [ALL]` plus `CHOWN`, `DAC_OVERRIDE`, `FOWNER`, `NET_ADMIN`, `NET_RAW`, `SYS_MODULE`,
`no-new-privileges`, a `tmpfs` for `/var/run/tailscale`, and a `tailscale status` healthcheck.
The kernel-mode tun device is what the app also used. Userspace mode (`TS_USERSPACE=true`) is not
in play.

### configuration

`.env` holds only plain, per-host values (`TARGET`, and a state path where one is bound). Everything else lives in `sops.env`, age-encrypted to that host's recipient. The rule `docker/<host>/*/sops.env` in `.sops.yaml` selects it:

| Key             | Value                                                        | Why                                                                                  |
| --------------- | ------------------------------------------------------------ | ------------------------------------------------------------------------------------ |
| `TS_AUTHKEY`    | single-use, non-ephemeral key                                | registration only. It is never consumed once state exists                            |
| `TS_AUTH_ONCE`  | `true`                                                       | do not re-auth or overwrite prefs on restart                                         |
| `TS_ACCEPT_DNS` | `true`                                                       | MagicDNS plus the split-DNS routes for `techtales.io` and friends                    |
| `TS_USERSPACE`  | `false`                                                      | kernel mode over `/dev/net/tun`                                                      |
| `TS_EXTRA_ARGS` | `--advertise-exit-node --accept-routes --advertise-routes=…` | gateway role. `--accept-routes` makes the LAN subnets reachable from the host itself |

The shared compose loads `env_file: ${SOPS_ENV_FILE:-sops.env}` only. A value placed in `.env` never reaches the container. Routing flags and the authkey must stay in `sops.env`.

## routing caveats

- Advertising an exit node makes tailscale disable SNAT for the advertised subnet routes. Return traffic depends on tailscaled's policy routing rather than NAT.
- tailscaled then tries a connmark `rp_filter` workaround by writing
  `net.ipv4.conf.all.src_valid_mark`. This fails in a container because `/proc/sys` mounts read-only.
  It logs `router: warning: failed to enable src_valid_mark`. The warning is harmless here: loose
  reverse-path filtering does not drop the marked return traffic, and bifrost sets
  `net.ipv4.conf.all.src_valid_mark = 1`.
- `ip6tables` is unavailable in the container because `modprobe` finds no `/lib/modules`. Netfilter is IPv4-only. Every advertised route is IPv4.
- **One daemon per host.** Two tailscaled instances sharing one state directory — and therefore one node key — make the tailnet flap between them. Stop the previous container before starting a new one.

## state and identity

Node identity is `tailscaled.state` in `TS_STATE_DIR`. Keeping it keeps the `100.x` address, the
device name, and the approved routes and exit-node flag. Losing it costs a fresh registration plus
manual approval in the tailnet admin console.

To move a node to a new stack without re-registering, copy `tailscaled.state` from the old `TS_STATE_DIR` to the new one. Keep the old stack stopped while the new stack runs.

## adding a host

1. Create `docker/<host>/tailscale/` with a shim copied from an existing host, plus `.env` carrying `TARGET=<host>`.
2. Encrypt `sops.env` to that host's age recipient. Add a `docker/<host>/*/sops.env` rule to `.sops.yaml` if the host has none yet.
3. Add an entry in `docker/.doco-cd.<host>.yaml`: `name: tailscale`, `working_dir`, `env_files: [.env]`.
4. Deploy, then approve any advertised routes and the exit-node flag for the new device. Set `TS_EXTRA_ARGS` to match what that host should advertise.

Hosts with a Docker-managed state volume need no preparation. Hosts binding a host path must have the path present, since the shim sets `create_host_path: false`.

## bifrost

doco-cd deploys the bifrost stack from `docker/.doco-cd.bifrost.yaml`. It advertises the exit node
plus the LAN routes `192.168.1.0/24`, `192.168.30.0/24`, and `192.168.100.0/24`. It runs on NixOS
with systemd-networkd and a persistent root. The original Lightwhale boot-reliability concerns that
blocked adoption no longer apply. Its shim sets `TS_DEBUG_FIREWALL_MODE: nftables` because the pinned NixOS
kernel (`nixos/modules/docker-lane.nix`) ships no `ip_tables` module. The host verify-suite audits the advertised route set.

## verification

From a client off the LAN:

```sh
tailscale ping bifrost
ping -c2 <host in each advertised subnet>
tailscale up --exit-node=bifrost && curl -s ifconfig.me   # expect the WAN address
tailscale up --exit-node=
```

On a host, `docker logs tailscale` should show `machineAuthorized=true` and no re-registration, and
`docker exec tailscale tailscale status` should list the node at its previous `100.x` address. On
bifrost, `docker exec tailscale tailscale debug prefs` must list the declared `AdvertisedRoutes`.
