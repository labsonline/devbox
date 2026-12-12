# Traefik

Shared ingress for the docker infra services. A single Traefik instance
terminates public TLS on ports 80/443 of the VM and routes by hostname
to the [NetBird](NETBIRD.md) and [Cosmian](COSMIAN.md) stacks
(`vpn.${DOMAIN_NAME}`, `kms.${DOMAIN_NAME}`). It owns both docker
networks, so it deploys **first**; the app stacks join them as
`external`. See [RUNBOOK.md](RUNBOOK.md#infra-services) for
where it fits in the full environment.

## Features

- One TLS entrypoint for every service: wildcard certificate, HTTP→HTTPS
  redirect, and gRPC-friendly timeouts (disabled for NetBird's
  long-lived streams)
- Owns the `netbird` (`172.30.0.0/24`) and `cosmian` (`172.20.0.0/24`)
  bridge networks with fixed addresses (`.10` in each) — NetBird trusts
  `172.30.0.10` as its reverse proxy
- Docker provider with `exposedbydefault=false`: services opt in via
  labels and name their network with `traefik.docker.network`
- File-provider certificate store ([tls.yml](../config/traefik/tls.yml))
  with `watch=true` — renewals are picked up in place, no restart
- Hardened: runs as a non-root user (`65532`) with `cap_drop: ALL`,
  `no-new-privileges`, and a read-only docker socket; the container-netns
  sysctl `net.ipv4.ip_unprivileged_port_start=0` stands in for
  `NET_BIND_SERVICE`, which never applies to non-root users

## Certificates

A wildcard certificate for `*.${DOMAIN_NAME}` lives in
`config/traefik/certs/tls.{crt,key}` (gitignored), issued by acme.sh via
DNS-01:

```sh
mkdir -p config/traefik/certs
acme.sh --issue \
  --dns dns_cf \
  -d ${DOMAIN_NAME} \
  -d "*.${DOMAIN_NAME}" \
  --fullchain-file config/traefik/certs/tls.crt \
  --key-file config/traefik/certs/tls.key

chmod 644 config/traefik/certs/*
```

Renewals overwrite the same files and the file provider's watch reloads
them live. Backends are dialed by container IP, so their certificate
hostnames never match — Traefik skips backend verification
(`serverstransport.insecureskipverify`).

## Installation

The container runs as a non-root user, which reaches the docker socket
through the host docker group. Copy the example env file (gitignored,
next to the compose file) and set that group's GID in it before the first
`up`. The file must hold the resolved number: neither systemd's
`EnvironmentFile=` nor compose expands `$( )` or accepts `export`, so
let the shell run the lookup while writing it. `DOMAIN_NAME` comes from
the environment:

```sh
cp config/traefik/traefik.example.env config/traefik/traefik.env
sed -i "s|^DOCKER_GID=.*|DOCKER_GID=$(stat -c %g /var/run/docker.sock)|" \
  config/traefik/traefik.env

export DOMAIN_NAME=sandbox.testplay.io
docker compose --env-file config/traefik/traefik.env \
  -f config/traefik/compose.yml up -d
```

On a deployed host, edit the copy in the unit's working directory
(`/opt/devbox/traefik/traefik.env`); the systemd unit loads it through
`EnvironmentFile=` and reads `DOMAIN_NAME` from `/etc/environment`.
Manual runs must pass `--env-file` (compose only auto-reads a file
literally named `.env`). This creates the `netbird`
and `cosmian` networks; bring up the app stacks afterwards. If the
variable is missing, compose refuses to start with a `required variable
DOCKER_GID` error; if the GID is stale (e.g. the file was copied from
another host), Traefik starts but the docker provider logs `permission
denied` on `/var/run/docker.sock` and no routers load.

To manage the stack with systemd, install
[config/traefik/cn.traefik.service](../config/traefik/cn.traefik.service)
(adjust `WorkingDirectory` to where the compose file lives on the
host). The unit loads `traefik.env` via `EnvironmentFile=` and uses
`docker compose up -d --wait`, so the dependent stacks (NetBird and
Cosmian, whose units order `After=cn.traefik.service`) start against a
live ingress:

```sh
sudo cp config/traefik/cn.traefik.service /etc/systemd/system/cn.traefik.service
sudo systemctl daemon-reload
sudo systemctl enable --now cn.traefik.service
```

## Adding a service

Attach the container to one of the Traefik-owned networks and label it:

```yaml
labels:
  - traefik.enable=true
  - traefik.docker.network=<network>
  - traefik.http.routers.<name>.rule=Host(`<host>.${DOMAIN_NAME}`)
  - traefik.http.routers.<name>.entrypoints=websecure
  - traefik.http.routers.<name>.tls=true
  - traefik.http.routers.<name>.service=<name>
  - traefik.http.services.<name>.loadbalancer.server.port=<port>
```

> [!IMPORTANT]
> Router and service names are global across the docker daemon — every
> stack Traefik watches shares one namespace. Prefix them with the stack
> name (`netbird-dashboard`, `netbird-grpc`) or Traefik rejects the duplicate
> definition and takes one of the sites down.

## Usage

```sh
docker logs traefik                  # router/certificate errors surface here
docker inspect traefik --format '{{.State.Health.Status}}'
curl -I https://vpn.${DOMAIN_NAME}
curl -I https://kms.${DOMAIN_NAME}
```
