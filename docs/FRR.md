# FRR

Containerized dual-stack FRR BGP speaker. Peers via eBGP dynamic
neighbors with a BGP control plane on a local bridge (Cilium in the
cluster) and installs received IPv4/IPv6 routes — typically
LoadBalancer host routes — into the host netns. No static routes
anywhere. Runs from its own compose stack
([config/frr/compose.yml](../config/frr/compose.yml)) — on the
container host for the ephemeral kind environment, or directly inside
the VM for the persistent k0s environment. See
[RUNBOOK.md](RUNBOOK.md#frr) for where it fits in the full environment.

## Features

- eBGP dynamic neighbors (`bgp listen range`, v4 and v6): peers survive
  cluster/node recreation without config changes
- Dual-stack via dual sessions: v4 sessions carry ipv4-unicast, v6
  sessions carry ipv6-unicast; `FRR_LISTEN_RANGE_V6` empty = v4-only
- BFD (15s/45s) for fast route withdrawal on teardown
- All topology values from `config/frr/frr.env`;
  `config/frr/frr.conf` rendered on the host via envsubst from
  [frr.conf.tmpl](../config/frr/frr.conf.tmpl)
- Optional per-AF advertisement back to peers (`FRR_ADVERTISE_NETWORK`,
  `FRR_ADVERTISE_NETWORK_V6`), e.g. VPN client subnets in no-NAT setups
- Host network; every daemon runs as the image's built-in `frr` user
  (uid 100, gid 101) with only the capabilities in `cap_add`, dropped
  to by FRR itself (zprivs) after a root start; `no-new-privileges`;
  a one-shot `setup` container fixes volume ownership before start

> [!IMPORTANT]
> Unlike BIND (see [BIND.md](BIND.md)), the frr service cannot use a
> compose `user:` override: docker never grants ambient capabilities
> to a non-root container user (`CapEff` stays 0 no matter what
> `cap_add` lists), and zebra must hold `CAP_NET_ADMIN` over the host
> netns to program routes — there is no sysctl escape hatch like port
> 53's `ip_unprivileged_port_start`. The container therefore starts as
> root with `cap_drop: ALL` plus a minimal `cap_add` set, and FRR's
> own privilege model (zprivs) setuids each daemon to `frr` (100:101,
> defined in the image's `/etc/passwd`) while retaining those
> capabilities. bgpd and bfdd refuse to start if any capability they
> request at `privs_init` (including `CAP_SYS_ADMIN`) is missing; only
> tini and watchfrr remain root. No filesystem caps (`DAC_OVERRIDE`,
> `CHOWN`) are granted: the `setup` service prepares the runtime
> volumes (frr-owned, group-writable) beforehand, and `group_add`
> puts the root processes in the `frr`/`frrvty` groups so watchfrr
> and the vtysh healthcheck can reach pidfiles and vty sockets.
> Verify with `docker top frr` — every daemon must show uid 100.

## Installation

Run from the repo root. Substitute `podman compose` for `docker
compose` on podman hosts (see [PODMAN.md](PODMAN.md)). The optional
template lines are computed as `*_LINE` variables in the shell and
rendered empty when the corresponding `frr.env` value is unset.

```sh
cp config/frr/frr.example.env config/frr/frr.env   # set router-id and bridge prefixes
set -a; source config/frr/frr.env; set +a
export FRR_LISTEN_RANGE_V6_LINE=${FRR_LISTEN_RANGE_V6:+" bgp listen range ${FRR_LISTEN_RANGE_V6} peer-group FABRIC"}
export FRR_ADVERTISE_LINE=${FRR_ADVERTISE_NETWORK:+"  network ${FRR_ADVERTISE_NETWORK}"}
export FRR_ADVERTISE_V6_LINE=${FRR_ADVERTISE_NETWORK_V6:+"  network ${FRR_ADVERTISE_NETWORK_V6}"}
envsubst <config/frr/frr.conf.tmpl >config/frr/frr.conf
docker compose --env-file config/frr/frr.env -f config/frr/compose.yml up -d
```

After changing `frr.env`, re-render (same `set -a` / `export` lines as
above) and restart:

```sh
envsubst <config/frr/frr.conf.tmpl >config/frr/frr.conf
docker compose --env-file config/frr/frr.env -f config/frr/compose.yml restart frr
```

`config/frr/frr.conf` and `frr.env` are generated/secret and
gitignored — commit only the template and `frr.example.env`.

To manage the stack with systemd, install
[config/frr/cn.frr.service](../config/frr/cn.frr.service) (adjust
`WorkingDirectory` to where the compose file lives on the host). The
unit loads `frr.env` via `EnvironmentFile=` and uses `docker compose
up -d --wait`, which blocks until the `show bgp summary` healthcheck
passes — so `frr.conf` must be rendered before the first start:

```sh
sudo cp config/frr/cn.frr.service /etc/systemd/system/cn.frr.service
sudo systemctl daemon-reload
sudo systemctl enable --now cn.frr.service
```

## Usage

```sh
docker compose --env-file config/frr/frr.env -f config/frr/compose.yml exec frr vtysh -c 'show bgp summary'
docker compose --env-file config/frr/frr.env -f config/frr/compose.yml exec frr vtysh -c 'show ip route bgp'
docker compose --env-file config/frr/frr.env -f config/frr/compose.yml exec frr vtysh -c 'show ipv6 route bgp'
ip route | grep bgp ; ip -6 route | grep bgp   # on the container host
```

Expect one session per node and address family in `show bgp summary`,
and one host route per LoadBalancer IP once services exist.

A handful of one-time startup log lines are expected and harmless:
each daemon flips `state -> down` once before its first connect, and
logs `failed to open thread log buffer ... Permission denied`
(crash-log buffering only — the dirs are created while the daemon is
still root, before the zprivs drop).

## Development

`frr.example.env` sets the image tag, hostname and ASNs; the router-id
and listen ranges are empty and must be filled in. The template is the
single source of truth for FRR syntax. Optional lines (v6 listen
range, advertisements) are computed as `*_LINE` variables in the shell
and dropped when empty. When promoting to the monorepo, replace
`envsubst` with Jinja2 rendering from `group_vars/all.yml`.
