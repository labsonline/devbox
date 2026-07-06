# FRR

Containerized dual-stack FRR BGP speaker. Peers via eBGP dynamic
neighbors with a BGP control plane on a local bridge (Cilium in the
cluster) and installs received IPv4/IPv6 routes — typically
LoadBalancer host routes — into the host netns. No static routes
anywhere. Runs from its own compose stack
([config/frr/compose.yaml](../config/frr/compose.yaml)) — on the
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
- Host network, runs as the unprivileged `frr` user with
  `no-new-privileges`; a one-shot `setup` container fixes volume
  ownership before start

## Installation

Run from the repo root. Substitute `podman compose` for `docker
compose` on podman hosts (see [PODMAN.md](PODMAN.md)). The optional
template lines are computed as `*_LINE` variables in the shell and
rendered empty when the corresponding `frr.env` value is unset.

```sh
cp config/frr/frr.example.env config/frr/frr.env   # edit ASNs, router-id, bridge prefixes
set -a; source config/frr/frr.env; set +a
export FRR_LISTEN_RANGE_V6_LINE=${FRR_LISTEN_RANGE_V6:+" bgp listen range ${FRR_LISTEN_RANGE_V6} peer-group FABRIC"}
export FRR_ADVERTISE_LINE=${FRR_ADVERTISE_NETWORK:+"  network ${FRR_ADVERTISE_NETWORK}"}
export FRR_ADVERTISE_V6_LINE=${FRR_ADVERTISE_NETWORK_V6:+"  network ${FRR_ADVERTISE_NETWORK_V6}"}
envsubst <config/frr/frr.conf.tmpl >config/frr/frr.conf
docker compose -f config/frr/compose.yaml up -d
```

After changing `frr.env`, re-render (same `set -a` / `export` lines as
above) and restart:

```sh
envsubst <config/frr/frr.conf.tmpl >config/frr/frr.conf
docker compose -f config/frr/compose.yaml restart frr
```

`config/frr/frr.conf` and `frr.env` are generated/secret and
gitignored — commit only the template and `frr.example.env`.

## Usage

```sh
docker compose -f config/frr/compose.yaml exec frr vtysh -c 'show bgp summary'
docker compose -f config/frr/compose.yaml exec frr vtysh -c 'show ip route bgp'
docker compose -f config/frr/compose.yaml exec frr vtysh -c 'show ipv6 route bgp'
ip route | grep bgp ; ip -6 route | grep bgp   # on the container host
```

Expect sessions = nodes × 2 families in `show bgp summary`, and one
host route per LoadBalancer IP once services exist.

## Development

Values in `frr.example.env` are kind/Cilium defaults; the template is
the single source of truth for FRR syntax. Optional lines (v6 listen
range, advertisements) are computed as `*_LINE` variables in the shell
and dropped when empty. When promoting to the monorepo, replace
`envsubst` with Jinja2 rendering from `group_vars/all.yml`.
