# Traefik

Shared ingress for the docker infra services. A single Traefik instance
terminates public TLS on ports 80/443 of the VM and routes by hostname
to the [NetBird](NETBIRD.md) and [OpenBao](OPENBAO.md) stacks
(`vpn.sandbox.testplay.io`, `vault.sandbox.testplay.io`). It owns both
docker networks, so it deploys **first**; the app stacks join those
networks as `external`. See [RUNBOOK.md](RUNBOOK.md#infra-services) for
where it fits in the full environment.

## Features

- One TLS entrypoint for every service: wildcard certificate, HTTP→HTTPS
  redirect, and gRPC-friendly timeouts (disabled for NetBird's
  long-lived streams)
- Owns the `netbird` (`172.30.0.0/24`) and `openbao` (`172.20.0.0/24`)
  bridge networks with fixed addresses (`.10` in each) — NetBird trusts
  `172.30.0.10` as its reverse proxy
- Docker provider with `exposedbydefault=false`: services opt in via
  labels and name their network with `traefik.docker.network`
- File-provider certificate store ([tls.yml](../config/traefik/tls.yml))
  with `watch=true` — renewals are picked up in place, no restart
- Hardened: `cap_drop: ALL` + `NET_BIND_SERVICE`, `no-new-privileges`,
  read-only docker socket

## Certificates

A wildcard certificate for `*.sandbox.testplay.io` lives in
`config/traefik/certs/tls.{crt,key}` (gitignored), issued by acme.sh via
DNS-01:

```sh
mkdir -p config/traefik/certs
acme.sh --issue \
  --dns dns_cf \
  -d sandbox.testplay.io \
  -d "*.sandbox.testplay.io" \
  --fullchain-file config/traefik/certs/tls.crt \
  --key-file config/traefik/certs/tls.key

chmod 644 config/traefik/certs/*
```

Renewals overwrite the same files and the file provider's watch reloads
them live. Backends are dialed by container IP, so their certificate
hostnames never match — Traefik skips backend verification
(`serverstransport.insecureskipverify`). OpenBao's own listener keeps a
separate cfssl-issued certificate
([OPENBAO.md](OPENBAO.md#backend-certificate)).

## Installation

```sh
docker compose -f config/traefik/compose.yaml up -d
```

This creates the `netbird` and `openbao` networks; bring up the app
stacks afterwards.

## Adding a service

Attach the container to one of the Traefik-owned networks and label it:

```yaml
labels:
  - traefik.enable=true
  - traefik.docker.network=<network>
  - traefik.http.routers.<name>.rule=Host(`<host>.sandbox.testplay.io`)
  - traefik.http.routers.<name>.entrypoints=websecure
  - traefik.http.routers.<name>.tls=true
  - traefik.http.routers.<name>.service=<name>
  - traefik.http.services.<name>.loadbalancer.server.port=<port>
```

> [!IMPORTANT]
> Router and service names are global across the docker daemon — every
> stack Traefik watches shares one namespace. Prefix them with the stack
> name (`netbird-dashboard`, `openbao`) or Traefik rejects the duplicate
> definition and takes one of the sites down.

## Usage

```sh
docker logs traefik                  # router/certificate errors surface here
docker inspect traefik --format '{{.State.Health.Status}}'
curl -I https://vpn.sandbox.testplay.io
curl -I https://vault.sandbox.testplay.io
```
