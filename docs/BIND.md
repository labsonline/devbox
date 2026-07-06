# BIND9

Authoritative BIND9 for the sandbox zone. Serves RFC2136 dynamic DNS
updates to **external-dns** (full zone) and **cert-manager** ACME
DNS-01 (`_acme-challenge` TXT only), gated by separate TSIG keys with
least-privilege `update-policy`. Dual-stack; no recursion. Runs from
its own compose stack
([config/bind/compose.yaml](../config/bind/compose.yaml)) — on the
container host for the ephemeral kind environment, or directly inside
the VM for the persistent k0s environment. See
[RUNBOOK.md](RUNBOOK.md#bind) for where it fits in the full
environment.

## Features

- RFC2136 dynamic updates with per-consumer TSIG (hmac-sha256)
- `update-policy` least-privilege: cert-manager scoped to TXT records
  only (ACME DNS-01); external-dns gets full zone write
- TSIG secrets generated with `openssl rand -base64 32` (see
  Installation)
- Dual-stack: listens on all IPv4/IPv6 interfaces; optional AAAA glue
- Config rendered on the host (envsubst) — stock image entrypoint,
  minimal capabilities (`NET_BIND_SERVICE` only), `no-new-privileges`
- Zone file seeded on first render; BIND owns it thereafter (journals)

## Installation

Run from the repo root. Substitute `podman compose` for `docker
compose` on podman hosts (see [PODMAN.md](PODMAN.md)). The zone
defaults to `sandbox.testplay.io`; set `BIND_ZONE` for another
`<environment>.<domain>`.

```sh
cp config/bind/bind.example.env config/bind/bind.env   # set BIND_ZONE and BIND_NS_IPV4 at minimum
# generate TSIG secrets once and append to bind.env
echo "BIND_TSIG_EXTERNAL_DNS_SECRET=$(openssl rand -base64 32)" >>config/bind/bind.env  # FIXME: use sed to update value
echo "BIND_TSIG_CERT_MANAGER_SECRET=$(openssl rand -base64 32)" >>config/bind/bind.env  # FIXME: use sed to update value
set -a; source config/bind/bind.env; set +a
export BIND_NS_AAAA_LINE=${BIND_NS_IPV6:+"ns1 IN  AAAA    ${BIND_NS_IPV6}"}
envsubst <config/bind/named.conf.keys.tmpl >config/bind/named.conf.keys
envsubst <config/bind/named.conf.local.tmpl >config/bind/named.conf.local
envsubst '${BIND_ZONE} ${BIND_DEFAULT_TTL} ${BIND_NS_IPV4} ${BIND_NS_AAAA_LINE}' \
  <config/bind/zones/db.zone.tmpl >"config/bind/zones/db.${BIND_ZONE}"
chmod 777 config/bind/zones   # BIND writes journals here (ephemeral data only)
docker compose -f config/bind/compose.yaml up -d
```

After adding secrets to `bind.env`, copy them out for the Kubernetes
Secret objects (see [Integration](#integration) below).

After changing `bind.env`, re-render and restart:

```sh
set -a; source config/bind/bind.env; set +a
envsubst <config/bind/named.conf.keys.tmpl >config/bind/named.conf.keys
envsubst <config/bind/named.conf.local.tmpl >config/bind/named.conf.local
docker compose -f config/bind/compose.yaml restart bind
```

To reset zone data, remove the rendered zone file (and its journal) and
re-seed from the template:

```sh
docker compose -f config/bind/compose.yaml down
rm -f "config/bind/zones/db.${BIND_ZONE}"*
set -a; source config/bind/bind.env; set +a
export BIND_NS_AAAA_LINE=${BIND_NS_IPV6:+"ns1 IN  AAAA    ${BIND_NS_IPV6}"}
envsubst '${BIND_ZONE} ${BIND_DEFAULT_TTL} ${BIND_NS_IPV4} ${BIND_NS_AAAA_LINE}' \
  <config/bind/zones/db.zone.tmpl >"config/bind/zones/db.${BIND_ZONE}"
docker compose -f config/bind/compose.yaml up -d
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
docker compose -f config/bind/compose.yaml exec bind rndc status

# Verify dynamic update (requires bind-utils / dnsutils on the host)
nsupdate -y hmac-sha256:<BIND_TSIG_EXTERNAL_DNS_NAME>:<SECRET> <<'EOF'
server <BIND_NS_IPV4>
zone <BIND_ZONE>
update add test.<BIND_ZONE> 300 A 1.2.3.4
send
EOF
dig @<BIND_NS_IPV4> test.<BIND_ZONE> A

# Inspect the zone
docker compose -f config/bind/compose.yaml exec bind rndc dumpdb -zones
```

## Development

Commit only: `config/bind/named.conf`, `config/bind/named.conf.options`,
`config/bind/named.conf.keys.tmpl`, `config/bind/named.conf.local.tmpl`,
`config/bind/zones/db.zone.tmpl`, `config/bind/compose.yaml`,
`config/bind/bind.example.env`, and this document. The rendered
`named.conf.keys`, `named.conf.local`, `bind.env`, and zone files are
generated/secret and gitignored.
When promoting to the monorepo, replace `envsubst` rendering with Jinja2
from `group_vars/all.yml`; TSIG secrets move to OpenBao.
