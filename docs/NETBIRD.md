# NetBird

Self-hosted [NetBird](https://netbird.io/) — the road-warrior VPN for
the sandbox, replacing the earlier wg-easy setup. The combined server
image (management, signal, relay, and embedded IdP in one process) and
the dashboard run behind the shared [Traefik](TRAEFIK.md) ingress at
`vpn.sandbox.testplay.io`; only STUN (`3478/udp`) is published
directly. The upstream `getting-started.sh` seeded the original
configuration, now maintained as a template in this repo. See
[RUNBOOK.md](RUNBOOK.md#infra-services) for where it fits in the full
environment.

## Features

- Single combined `netbird-server` container plus the nginx-based
  dashboard — no separate signal/relay/IdP deployments
- All HTTP/gRPC traffic (dashboard, API, OAuth2, signal, relay
  WebSocket) multiplexed through Traefik on 443; gRPC uses an h2c
  backend service
- Trusts Traefik by its fixed address (`reverseProxy.trustedHTTPProxies:
  172.30.0.10/32`) so client IPs survive proxying
- Secrets (`authSecret`, sqlite `encryptionKey`) rendered from
  [config.yaml.tmpl](../config/netbird/config.yaml.tmpl) into the
  gitignored `config.yaml`
- Image tags pinned via `NETBIRD_IMAGE_TAG` /
  `NETBIRD_DASHBOARD_IMAGE_TAG` with sane defaults
- Hardened: `cap_drop: ALL` (server adds only `NET_BIND_SERVICE` for its
  in-container `:80` listener), `no-new-privileges`

## Configuration

`config.yaml` is rendered on the host from the template (gitignored,
same pattern as `config/bind` and `config/frr`). Substitution is scoped
so envsubst cannot mangle anything else:

```sh
cp config/netbird/netbird.example.env config/netbird/netbird.env   # fill in secrets
set -a; source config/netbird/netbird.env; set +a
envsubst '${DOMAIN_NAME} ${NETBIRD_AUTH_SECRET} ${NETBIRD_ENCRYPTION_KEY}' \
  <config/netbird/config.yaml.tmpl >config/netbird/config.yaml
```

Generate the two secrets with `openssl rand -base64 32`. The dashboard
reads its OIDC settings from `dashboard.env` (copy
`dashboard.example.env`; the defaults target the embedded IdP at
`https://vpn.sandbox.testplay.io/oauth2`).

> [!CAUTION]
> Changing `NETBIRD_ENCRYPTION_KEY` after first start orphans the
> existing sqlite store — every peer, user, and setup key becomes
> unreadable.

## Installation

The stack joins the external `netbird` network, so
[Traefik](TRAEFIK.md#installation) must be up first:

```sh
cp config/netbird/dashboard.example.env config/netbird/dashboard.env   # fill in secrets
docker compose -f config/netbird/compose.yml up -d
```

<!-- TODO: configure - groups, networks, nameservers, users, peers -->

## Usage

Browse `https://vpn.sandbox.testplay.io` for the dashboard (admin user
is created by the embedded IdP on first login). Enroll a client:

```sh
netbird up --management-url https://vpn.sandbox.testplay.io
netbird status
```

Server-side checks:

```sh
docker logs netbird
docker inspect netbird --format '{{.State.Health.Status}}'
```

The healthcheck probes the metrics port (`:9090`) rather than the
dedicated health listener — in combined mode the relay is multiplexed
onto the management port and registers no standalone listener, so
`:9000/health` always reports unhealthy.

## Development

Commit only the template, the example env files, and the compose file;
the rendered `config.yaml`, `netbird.env`, and `dashboard.env` are
gitignored. `data:/var/lib/netbird` (named volume) holds the sqlite
store — `docker compose down -v` deletes every peer.
