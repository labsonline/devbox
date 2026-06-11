# FRR

Generic containerized dual-stack FRR BGP speaker for ephemeral
environments. Peers via eBGP dynamic neighbors with a BGP control plane on
a local bridge (e.g. Cilium in kind) and installs received IPv4/IPv6
routes — typically LoadBalancer host routes — into the host netns. No
static routes anywhere. Runs as the `frr` profile of the root
[compose.yaml](../compose.yaml) in both sandbox paths — on the container
host for the ephemeral kind environment, or directly inside the VM for
the persistent k0s environment. See
[RUNBOOK.md](RUNBOOK.md#frr) for where it fits in the full
environment.

## Features

- eBGP dynamic neighbors (`bgp listen range`, v4 and v6): peers survive
  cluster/node recreation without config changes
- Dual-stack via dual sessions: v4 sessions carry ipv4-unicast, v6
  sessions carry ipv6-unicast; `FRR_LISTEN_RANGE_V6` empty = v4-only
- BFD (15s/45s) for fast route withdrawal on teardown
- All topology values from `.env`; `config/frr/frr.conf` rendered on the
  host via envsubst from `config/frr/frr.conf.tmpl`
- Optional per-AF advertisement back to peers (`FRR_ADVERTISE_NETWORK`,
  `FRR_ADVERTISE_NETWORK_V6`), e.g. wg client subnets in no-NAT setups
- Host network, minimal capabilities, `no-new-privileges`

## Installation

Run from the repo root. Substitute `podman compose` for `docker compose`
on podman hosts (see [PODMAN.md](PODMAN.md)). The optional template lines
are computed as `*_LINE` variables in the shell and rendered empty when
the corresponding `.env` value is unset.

```sh
cp example.env .env   # edit ASNs, router-id, bridge prefixes
set -a; source .env; set +a
export FRR_LISTEN_RANGE_V6_LINE=${FRR_LISTEN_RANGE_V6:+" bgp listen range ${FRR_LISTEN_RANGE_V6} peer-group FABRIC"}
export FRR_ADVERTISE_LINE=${FRR_ADVERTISE_NETWORK:+"  network ${FRR_ADVERTISE_NETWORK}"}
export FRR_ADVERTISE_V6_LINE=${FRR_ADVERTISE_NETWORK_V6:+"  network ${FRR_ADVERTISE_NETWORK_V6}"}
envsubst < config/frr/frr.conf.tmpl > config/frr/frr.conf
docker compose --profile frr up -d
```

After changing `.env`, re-render (same `set -a` / `export` lines as
above) and restart:

```sh
envsubst < config/frr/frr.conf.tmpl > config/frr/frr.conf
docker compose --profile frr restart frr
```

`config/frr/frr.conf` and `.env` are generated/secret and gitignored —
commit only the template and `example.env`.

## Usage

```sh
docker compose --profile frr exec frr vtysh -c 'show bgp summary'
docker compose --profile frr exec frr vtysh -c 'show ip route bgp'
docker compose --profile frr exec frr vtysh -c 'show ipv6 route bgp'
ip route | grep bgp ; ip -6 route | grep bgp   # in VM on macOS
```

## Development

Values in `example.env` are kind/Cilium defaults; the template is the
single source of truth for FRR syntax. Optional lines (v6 listen range,
advertisements) are computed as `*_LINE` variables in the shell and
dropped when empty. When promoting to the monorepo, replace `envsubst`
with Jinja2 rendering from `group_vars/all.yml`.
