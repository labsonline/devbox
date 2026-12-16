# BIND9

Authoritative BIND9 for the sandbox zone. Serves RFC2136 dynamic DNS
updates to **external-dns** (full zone) and **cert-manager** ACME
DNS-01 (`_acme-challenge` TXT only), gated by separate TSIG keys with
least-privilege `update-policy`. Dual-stack; recursion is limited to
local networks (VPN clients) and forwarded to upstream resolvers. Runs
from its own compose stack
([config/bind/compose.yml](../config/bind/compose.yml)) — on the
container host for the ephemeral kind environment, or directly inside
the VM for the persistent k0s environment. See
[RUNBOOK.md](RUNBOOK.md#bind) for where it fits in the full
environment.

## Table of Contents

- [Features](#features)
- [Installation](#installation)
- [Integration](#integration)
- [Usage](#usage)
- [Troubleshooting](#troubleshooting)
- [Development](#development)

## Features

- RFC2136 dynamic updates with per-consumer TSIG (hmac-sha256)
- `update-policy` least-privilege: cert-manager scoped to TXT records
  only (ACME DNS-01); external-dns gets full zone write
- TSIG and rndc secrets generated with `openssl rand -base64 32` (see
  Installation)
- Dual-stack: listens on all IPv4/IPv6 interfaces; optional AAAA glue
- Config rendered on the host (envsubst) — stock image entrypoint,
  non-root (`_daemon_`, uid 584792), all capabilities dropped,
  `no-new-privileges`
- Zone file seeded on first render; a one-shot `setup` container hands
  `zones/` to the container user, and BIND owns it thereafter (journals)
- A `maas.<zone>` static-stub zone that hands that subdomain to MAAS DNS
- Healthcheck via `rndc status` on the localhost control channel,
  keyed by the rendered `rndc.key`

> [!IMPORTANT]
> The container runs as the image's non-root `_daemon_` user
> (uid 584792) with **all** capabilities dropped. Under
> `network_mode: host` a non-root user cannot bind port 53 by default
> (ports below 1024 are privileged, and `cap_add` never grants ambient
> capabilities to a non-root user), so the host must lower the
> threshold: `net.ipv4.ip_unprivileged_port_start=53`.
> [cn.bind.service](../config/bind/cn.bind.service) sets it on every start
> (`ExecStartPre=+`); for manual runs set it once via `sysctl.d` (see
> Installation). Without it named logs
> `creating IPv4 interface ... failed; interface ignored` on every
> interface and serves nothing. Tradeoff: the sysctl is host-wide, so
> ports ≥ 53 become bindable by any local user — acceptable on a
> single-purpose sandbox VM. Contrast with [FRR.md](FRR.md): named
> needs no capabilities at all, so a compose `user:` override works
> here; FRR's daemons must retain kernel capabilities and therefore
> start as root and drop to `frr` themselves.

## Installation

Run from the repo root. Substitute `podman compose` for `docker
compose` on podman hosts (see [PODMAN.md](PODMAN.md)). The zone
defaults to `sandbox.testplay.io`; set `BIND_ZONE` for another
`<environment>.<domain>`.

```sh
cp config/bind/bind.example.env config/bind/bind.env   # set BIND_NS_IPV4 and the MAAS_DNS_* at minimum
# generate the TSIG and rndc secrets once; keep the default key names,
# because named.conf.local.tmpl refers to the key "externaldns"
for name in BIND_TSIG_EXTERNAL_DNS_SECRET BIND_TSIG_CERT_MANAGER_SECRET BIND_RNDC_SECRET; do
  sed -i.bak "s|^${name}=.*|${name}=\"$(openssl rand -base64 32)\"|" config/bind/bind.env
done
rm config/bind/bind.env.bak
export DOMAIN_NAME=sandbox.testplay.io
set -a; source config/bind/bind.env; set +a
export BIND_NS_AAAA_LINE=${BIND_NS_IPV6:+"ns IN  AAAA    ${BIND_NS_IPV6}"}
export BIND_PROXY_AAAA_LINE=${BIND_NS_IPV6:+"px IN  AAAA    ${BIND_NS_IPV6}"}
export BIND_PROXY_WILDCARD_AAAA_LINE=${BIND_NS_IPV6:+"*.px IN  AAAA    ${BIND_NS_IPV6}"}
export BIND_VPN_AAAA_LINE=${BIND_NS_IPV6:+"vpn IN  AAAA    ${BIND_NS_IPV6}"}
export BIND_VAULT_AAAA_LINE=${BIND_NS_IPV6:+"vault IN  AAAA    ${BIND_NS_IPV6}"}
export BIND_REDFISH_AAAA_LINE=${BIND_REDFISH_IPV6:+"redfish IN  AAAA    ${BIND_REDFISH_IPV6}"}
export BIND_KCM_AAAA_LINE=${KCM_NS_IPV6:+"kcm IN  AAAA    ${KCM_NS_IPV6}"}
envsubst <config/bind/named.conf.keys.tmpl >config/bind/named.conf.keys
envsubst <config/bind/named.conf.local.tmpl >config/bind/named.conf.local
envsubst <config/bind/rndc.key.tmpl >config/bind/rndc.key
envsubst '${BIND_ZONE} ${BIND_DEFAULT_TTL} ${BIND_NS_IPV4} ${BIND_NS_AAAA_LINE} \
  ${BIND_PROXY_AAAA_LINE} ${BIND_PROXY_WILDCARD_AAAA_LINE} ${BIND_VPN_AAAA_LINE} ${BIND_VAULT_AAAA_LINE} \
  ${BIND_REDFISH_IPV4} ${BIND_REDFISH_AAAA_LINE} ${KCM_NS_IPV4} ${BIND_KCM_AAAA_LINE}' \
  <config/bind/zones/db.zone.tmpl >"config/bind/zones/db.${BIND_ZONE}"
# allow the non-root container user to bind port 53 (persistent; see note above)
echo 'net.ipv4.ip_unprivileged_port_start=53' | sudo tee /etc/sysctl.d/90-bind-port53.conf
sudo sysctl --system
docker compose --env-file config/bind/bind.env -f config/bind/compose.yml up -d
```

Without MAAS, delete the `maas.<zone>` block from the rendered
`named.conf.local`: empty `MAAS_DNS_*` values stop named from starting.

### Optional records

The seeded zone holds only the `ns` record. To publish others, remove the
leading `;` from their lines in
[db.zone.tmpl](../config/bind/zones/db.zone.tmpl) before the first start:

| Records       | Names                              | Variables in `bind.env`                  |
| ------------- | ---------------------------------- | ---------------------------------------- |
| Proxy         | `px`, `*.px`, and a `*` wildcard   | `BIND_NS_IPV4`, `BIND_NS_IPV6`           |
| VPN (NetBird) | `vpn`                              | `BIND_NS_IPV4`, `BIND_NS_IPV6`           |
| Vault         | `vault`                            | `BIND_NS_IPV4`, `BIND_NS_IPV6`           |
| Redfish       | `redfish`                          | `BIND_REDFISH_IPV4`, `BIND_REDFISH_IPV6` |
| KCM           | `kcm`                              | `KCM_NS_IPV4`, `KCM_NS_IPV6`             |

Uncomment an `AAAA` line only when its IPv6 variable is set. The last
proxy line is a `*` wildcard `CNAME` that points every unlisted name at
`px`.

> [!NOTE]
> No `chmod`/`chown` on `zones/` is needed: the one-shot `setup`
> service in the compose stack chowns it to the container user
> (`_daemon_`, uid 584792) before named starts. Host-side edits to
> zone data after the first start require `sudo` (see the reset flow
> below).

After adding secrets to `bind.env`, copy them out for the Kubernetes
Secret objects (see [Integration](#integration) below).

After changing `bind.env`, re-render and restart:

```sh
set -a; source config/bind/bind.env; set +a
envsubst <config/bind/named.conf.keys.tmpl >config/bind/named.conf.keys
envsubst <config/bind/named.conf.local.tmpl >config/bind/named.conf.local
envsubst <config/bind/rndc.key.tmpl >config/bind/rndc.key
docker compose --env-file config/bind/bind.env -f config/bind/compose.yml restart bind
```

To manage the stack with systemd, install
[config/bind/cn.bind.service](../config/bind/cn.bind.service) (adjust
`WorkingDirectory` to where the compose file lives on the host):

```sh
sudo cp config/bind/cn.bind.service /etc/systemd/system/cn.bind.service
sudo systemctl daemon-reload
sudo systemctl enable --now cn.bind.service
```

The unit uses `docker compose up -d --wait`, which blocks until the
`rndc status` healthcheck passes — so `rndc.key` must be rendered
before the first start.

To reset zone data, remove the rendered zone file (and its journal) and
re-seed from the template:

```sh
docker compose --env-file config/bind/bind.env -f config/bind/compose.yml down
# zones/ is owned by the container user (uid 584792) after first start;
# take it back before re-seeding (the setup service re-chowns on next up)
sudo chown -R "$(id -u):$(id -g)" config/bind/zones
export DOMAIN_NAME=sandbox.testplay.io
set -a; source config/bind/bind.env; set +a
rm -f "config/bind/zones/db.${BIND_ZONE:?}"*
# now repeat the "export BIND_*_AAAA_LINE" lines and the zone envsubst
# command from the installation block above
docker compose --env-file config/bind/bind.env -f config/bind/compose.yml up -d
```

> [!CAUTION]
> Resetting zone data destroys every dynamic record BIND has accepted
> (external-dns entries, ACME challenge TXTs). Keep
> `config/bind/zones/db.zone.tmpl` — it is the committed seed template.

## Integration

### external-dns (RFC2136 provider)

Add to the external-dns deployment args:

```yaml
- --provider=rfc2136
- --rfc2136-host=<BIND_NS_IPV4>
- --rfc2136-port=53
- --rfc2136-zone=<BIND_ZONE>
- --rfc2136-tsig-keyname=<BIND_TSIG_EXTERNAL_DNS_NAME>
- --rfc2136-tsig-secret-alg=hmac-sha256
- --rfc2136-tsig-secret=$(EXTERNAL_DNS_RFC2136_TSIG_SECRET)
- --rfc2136-tsig-axfr
```

Kubernetes Secret:

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: external-dns-tsig
  namespace: external-dns
stringData:
  tsig-secret: "<BIND_TSIG_EXTERNAL_DNS_SECRET from bind.env>"
```

Reference in the deployment as `EXTERNAL_DNS_RFC2136_TSIG_SECRET`.

### cert-manager (ACME DNS-01 / RFC2136)

Kubernetes Secret:

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: cert-manager-tsig
  namespace: cert-manager
stringData:
  tsig-secret-key: "<BIND_TSIG_CERT_MANAGER_SECRET from bind.env>"
```

ClusterIssuer:

```yaml
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: letsencrypt-dns01
spec:
  acme:
    server: https://acme-v02.api.letsencrypt.org/directory
    privateKeySecretRef:
      name: letsencrypt-account-key
    solvers:
      - dns01:
          rfc2136:
            nameserver: "<BIND_NS_IPV4>:53"
            tsigKeyName: "<BIND_TSIG_CERT_MANAGER_NAME>"
            tsigAlgorithm: HMACSHA256
            tsigSecretSecretRef:
              name: cert-manager-tsig
              key: tsig-secret-key
```

## Usage

```sh
# Check BIND status
docker compose --env-file config/bind/bind.env -f config/bind/compose.yml exec bind rndc status

# Verify dynamic update (requires bind-utils / dnsutils on the host)
nsupdate -y hmac-sha256:<BIND_TSIG_EXTERNAL_DNS_NAME>:<SECRET> <<'EOF'
server <BIND_NS_IPV4>
zone <BIND_ZONE>
update add test.<BIND_ZONE> 300 A 1.2.3.4
send
EOF
dig @<BIND_NS_IPV4> test.<BIND_ZONE> A

# Inspect the zone
docker compose --env-file config/bind/bind.env -f config/bind/compose.yml exec bind rndc dumpdb -zones
```

### macOS

```sh
sudo mkdir -p /etc/resolver
sudo tee /etc/resolver/${BIND_ZONE} <<EOF
domain ${BIND_ZONE}
search ${BIND_ZONE}
nameserver ${BIND_NS_IPV4}
nameserver ${BIND_NS_IPV6}
EOF
```

## Troubleshooting

The image supervises named with pebble, and `docker compose logs` only
shows pebble's supervisor lines (start attempts, backoff, exit codes) —
not named's own output. To see why named actually failed, read the
service log:

```sh
docker compose --env-file config/bind/bind.env -f config/bind/compose.yml exec bind pebble logs dns-server
```

Failure signatures seen in practice:

- `directory '/var/cache/bind' is not writable` — the `setup` service
  did not run (e.g. `docker compose up bind` alone, or `zones/` was
  re-chowned on the host after the last `up`)
- `creating IPv4 interface ... failed; interface ignored` on every
  interface — named is running but could not bind port 53;
  `net.ipv4.ip_unprivileged_port_start` was not lowered to 53 (see
  Installation), or another process holds the port
- `rndc: neither /etc/bind/rndc.conf nor /etc/bind/rndc.key was found` —
  `rndc.key` was not rendered or its mount is missing; the healthcheck
  can never pass without it

The image is chiseled: there is no shell inside the container, so
`docker exec bind sh` fails. Use `docker top bind` from the host to
inspect processes, and `pebble logs` / `rndc` for everything else.

## Development

Commit only: `config/bind/named.conf`, `config/bind/named.conf.options`,
`config/bind/named.conf.keys.tmpl`, `config/bind/named.conf.local.tmpl`,
`config/bind/rndc.key.tmpl`, `config/bind/zones/db.zone.tmpl`,
`config/bind/compose.yml`, `config/bind/cn.bind.service`,
`config/bind/bind.example.env`, and this document. The rendered
`named.conf.keys`, `named.conf.local`, `rndc.key`, `bind.env`, and zone
files are generated/secret and gitignored.
When promoting to the monorepo, replace `envsubst` rendering with Jinja2
from `group_vars/all.yml`; TSIG secrets move to OpenBao.
