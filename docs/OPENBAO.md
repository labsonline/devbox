# OpenBao

Secrets manager for the sandbox, served behind the shared
[Traefik](TRAEFIK.md) ingress at `vault.sandbox.testplay.io`. The image
is a custom build ([Dockerfile](../config/openbao/Dockerfile)) of
`openbao-hsm-ubi` with SoftHSM2 compiled in: the PKCS#11 seal
auto-unseals OpenBao from a software HSM token, and an entrypoint
wrapper bootstraps the token and its RSA/HMAC keys on first start. See
[RUNBOOK.md](RUNBOOK.md#infra-services) for where it fits in the full
environment.

## Features

- PKCS#11 (SoftHSM2) auto-unseal — no manual unseal after restarts;
  token material persists in the `tokens` named volume
- Declarative first-start setup via `initialize` stanzas in
  [openbao.hcl.tmpl](../config/openbao/openbao.hcl.tmpl): userpass
  auth, a `superuser` policy, and an admin user whose password comes
  from `BAO_INITIAL_ADMIN_PASSWORD`
- Own TLS listener on `:8200` with a cfssl-issued certificate from the
  internal PKI (Traefik terminates the public wildcard in front)
- Hardened: `cap_drop: ALL` + `IPC_LOCK`, `no-new-privileges`
- File storage backend in the `data` named volume

## Configuration

`openbao.hcl` is rendered on the host from the template (gitignored,
same pattern as `config/bind` and `config/frr`). Substitution is scoped
to `${DOMAIN_NAME}` so the HCL `initialize` blocks pass through
untouched:

```sh
cp config/openbao/openbao.example.env config/openbao/openbao.env   # set pins/password
cp config/openbao/openbao.hcl.tmpl config/openbao/openbao.hcl
```

`openbao.env` also carries the HSM settings consumed by the entrypoint
(`BAO_HSM_PIN`, `BAO_HSM_SO_PIN`, key labels, `BAO_HSM_GENERATE_KEY`)
and `BAO_INITIAL_ADMIN_PASSWORD`.

## Backend certificate

Traefik dials the backend with verification disabled, so this
certificate only needs to exist — it comes from the internal PKI
(chain generation in the [README](../README.md#pki)):

```sh
yq '.openbao' config/cert.yaml -o json >pki/openbao.json

cfssl gencert \
  -ca pki/intermediate.pem \
  -ca-key pki/intermediate-key.pem \
  -config pki/openssl.json \
  -profile server pki/openbao.json | cfssljson -bare pki/openbao

mkdir -p config/openbao/certs
cp pki/openbao.pem config/openbao/certs/tls.crt
cp pki/openbao-key.pem config/openbao/certs/tls.key

cat pki/intermediate-full.pem >>config/openbao/certs/tls.crt
chmod 644 config/openbao/certs/*
```

## Installation

The stack joins the external `openbao` network, so
[Traefik](TRAEFIK.md#installation) must be up first:

```sh
docker compose -f config/openbao/compose.yaml up -d --build
```

<!-- TODO: configuration -->

## Usage

```sh
export BAO_ADDR=https://vault.sandbox.testplay.io
bao status
bao login -method=userpass username=admin
```

The container healthcheck hits `/v1/sys/health`, which returns 200 only
when initialized, unsealed, and active — the container reports
unhealthy while sealed or before first initialization. With the PKCS#11
seal this resolves itself once auto-unseal completes; a persistently
unhealthy container usually means the HSM token or pins in
`openbao.env` do not match the `tokens` volume.

## Development

Commit only the template, `openbao.example.env`, the Dockerfile,
entrypoint, and compose file; the rendered `openbao.hcl`,
`openbao.env`, and `certs/` are gitignored. The `data` and `tokens`
volumes together are the complete state — losing `tokens` loses the
unseal keys.
