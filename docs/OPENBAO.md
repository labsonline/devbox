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
- Hardened: `cap_drop: ALL` + `IPC_LOCK`, `no-new-privileges`,
  explicit non-root `user: 100:1000` (openbao:openbao in the image)
- File storage backend in the `data` named volume
- systemd-managed via [openbao.service](../config/openbao/openbao.service);
  enabling it also creates a `vault.service` alias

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
docker compose -f config/openbao/compose.yml up -d --build
```

To manage the stack with systemd, install
[config/openbao/openbao.service](../config/openbao/openbao.service)
(adjust `WorkingDirectory` to where the compose file lives on the
host). The unit requires `traefik.service` (owner of the external
network) and uses `docker compose up -d --build --wait`, which blocks
until the `/v1/sys/health` healthcheck passes — initialized,
auto-unsealed, and active. Enabling it also creates a `vault.service`
alias, so `systemctl status/restart vault` work too:

```sh
sudo cp config/openbao/openbao.service /etc/systemd/system/openbao.service
sudo systemctl daemon-reload
sudo systemctl enable --now openbao.service
```

<!-- TODO: configuration -->
## Seting Up Vault

### SSH

```sh
WORKSPACE="$HOME/workspace"
CONFIG="$WORKSPACE/modules/config"

SSH="pki/ssh"
PKI=pki

source config/openbao/openbao.env
source config/bind/bind.env

# generate ssh ca
mkdir -p $SSH
ssh-keygen -t ed25519 -f $SSH/ca -C "Sandbox SSH CA" -N ""

# login to openbao
vault login -method=userpass username=admin password=$BAO_INITIAL_ADMIN_PASSWORD

# create sandbox namespace
vault namespace create sandbox

# configure policies
vault policy write -namespace=sandbox admin $CONFIG/policy/vault/admin.hcl
vault policy write -namespace=sandbox auth $CONFIG/policy/vault/auth.hcl
vault policy write -namespace=sandbox oidc $CONFIG/policy/vault/oidc.hcl
vault policy write -namespace=sandbox pki $CONFIG/policy/vault/pki.hcl
vault policy write -namespace=sandbox ssh $CONFIG/policy/vault/ssh.hcl
vault policy write -namespace=sandbox superuser $CONFIG/policy/vault/eso.hcl
vault policy write -namespace=sandbox superuser $CONFIG/policy/vault/su.hcl

# configure auth
vault auth enable -namespace=sandbox approle
vault auth enable -namespace=sandbox userpass
vault write -namespace=sandbox sys/auth/userpass/tune listing_visibility=unauth

vault write -namespace=sandbox identity/entity \
  disabled=false \
  metadata=email=admin@testplay.io \
  name=admin \
  policies=auth,superuser
ADMIN_ID=$(vault read -namespace=sandbox -field=id identity/entity/name/admin)

vault write -namespace=sandbox identity/group member_entity_ids=$ADMIN_ID name=admins policies=default,admin,ssh
ADMIN_GROUP_ID=$(vault read -namespace=sandbox -field=id identity/group/name/admins)

vault write -namespace=sandbox identity/group member_group_ids=$ADMIN_GROUP_ID name=users policies=default
GROUP_ID=$(vault read -namespace=sandbox -field=id identity/group/name/users)

USERPASS_ACCESSOR=$(vault auth list -namespace=sandbox -detailed -format yaml | yq '.userpass/.accessor')
vault write -namespace=sandbox identity/entity-alias \
  canonical_id=$ADMIN_ID \
  mount_accessor=$USERPASS_ACCESSOR \
  name=admin

# configure admin user
vault write -namespace=sandbox auth/userpass/users/admin \
  password=$BAO_INITIAL_ADMIN_PASSWORD

# configure oidc
vault write -namespace=sandbox identity/oidc/assignment/admins group_ids=$ADMIN_GROUP_ID
vault write -namespace=sandbox identity/oidc/assignment/users group_ids=$GROUP_ID

vault write -namespace=sandbox identity/oidc/key/default \
  algorithm=RS256 \
  allowed_client_ids="*" \
  rotation_period=1h \
  verification_ttl=2h

vault write -namespace=sandbox identity/oidc/scope/email template="$(cat $CONFIG/vault/email.hcl | base64)"
vault write -namespace=sandbox identity/oidc/scope/groups template="$(cat $CONFIG/vault/groups.hcl | base64)"
vault write -namespace=sandbox identity/oidc/scope/username template="$(cat $CONFIG/vault/username.hcl | base64)"
vault write -namespace=sandbox identity/oidc/scope/profile template="$(cat $CONFIG/vault/profile.hcl | base64)"

vault write -namespace=sandbox identity/oidc/provider/default \
  allowed_client_ids="*" \
  scopes_supported=groups,email,username,profile \
  issuer=$BAO_ADDR

vault write -namespace=sandbox identity/oidc/role/default \
  allowed_redirect_uris="*" \
  key=default \
  ttl=1h \
  template=@$CONFIG/vault/oidc.hcl
  user_claim=sub

vault write -namespace=sandbox identity/oidc/client/sample \
  assignments=allow_all \
  id_token_ttl=1h \
  redirect_uris=https://localhost:5555/callback,http://localhost:5555/callback \

# create oidc client
vault write -namespace=sandbox identity/oidc/client/netbird \
  access_token_ttl=1h \
  assignments=admins,users \
  id_token_ttl=30m \
  key=default \
  redirect_uris=https://vpn.$DOMAIN_NAME/oauth2/callback \
  logout_uris=https://vpn.$DOMAIN_NAME/oauth2/logout/callback

# configure mfa
TOTP_METHOD_ID=$(vault write -namespace=sandbox identity/mfa/method/totp \
  -format=yaml \
  algorithm=SHA256 \
  digits=6 \
  generate=true \
  issuer=Vault \
  key_size=30 \
  period=30 | yq '.data.method_id')

vault write -f -namespace=sandbox -field=barcode identity/mfa/method/totp/admin-generate \
  entity_id=$ADMIN_ID \
  method_id=$TOTP_METHOD_ID | base64 -d > hack/mfa.png

USERPASS_ACCESSOR=$(vault auth list -namespace=sandbox -format=yaml --detailed | yq '.userpass/.accessor')
vault write -namespace=sandbox identity/mfa/login-enforcement/default auth_method_accessors=$USERPASS_ACCESSOR mfa_method_ids=$TOTP_METHOD_ID

# configure ssh
vault secrets enable -namespace=sandbox ssh
vault write -namespace=sandbox ssh/config/ca private_key=@$SSH/ca public_key=@$SSH/ca.pub
# FIXME: change to envstr(DOMAIN_NAME),*.envstr(DOMAIN_NAME)
cat $CONFIG/vault/host.hcl |
  yq '.allowed_domains = "sandbox.testplay.io,*.sandbox.testplay.io"' |
  vault write -namespace=sandbox ssh/roles/host -
cat $CONFIG/vault/user.hcl | vault write -namespace=sandbox ssh/roles/user -

# configure pki
vault secrets enable -namespace=sandbox pki

cp $PKI/ca.pem $PKI/ca-bundle.pem
cat $PKI/ca-key.pem >>$PKI/ca-bundle.pem

cp $PKI/intermediate-full.pem $PKI/intermediate-bundle.pem
cat $PKI/intermediate-key.pem >>$PKI/intermediate-bundle.pem

ROOT_CA_ID=$(vault write -namespace=sandbox -format=yaml pki/config/ca pem_bundle=@$PKI/ca-bundle.pem ttl=87600h | yq '.data.imported_issuers[]')
vault write -namespace=sandbox pki/issuer/$ROOT_CA_ID issuer_name=root

INTERMEDIATE_CA_ID=$(vault write -namespace=sandbox -format=yaml pki/issuers/import/bundle pem_bundle=@$PKI/intermediate-bundle.pem | yq '.data.imported_issuers[]')
vault write -namespace=sandbox pki/issuer/$INTERMEDIATE_CA_ID issuer_name=intermediate
vault write -namespace=sandbox pki/root/replace default=intermediate

vault write -namespace=sandbox pki/roles/$DOMAIN_NAME \
  issuer_ref=intermediate \
  allowed_domains=$DOMAIN_NAME \
  allow_bare_domains=true \
  allow_subdomains=true \
  allow_localhost=false \
  allowed_ip_sans=true \
  allowed_wildcard_certificates=true \
  enforced_hostnames=true \
  digital_signature=true \
  key_agreement=false \
  key_encipherment=true \
  server_auth=true \
  max_ttl=720h

vault write -namespace=sandbox pki/config/cluster aia_path=$BAO_ADDR/v1/sandbox/pki path=$BAO_ADDR/v1/sandbox/pki
vault write -namespace=sandbox pki/config/urls \
  issuing_certificates=$BAO_ADDR/v1/pki/issuer/$INTERMEDIATE_CA_ID/der \
  crl_distribution_points=$BAO_ADDR/v1/pki/issuer/$INTERMEDIATE_CA_ID/crl/der \
  ocsp_servers=$BAO_ADDR/v1/pki/ocsp \
  enable_templating=true

vault secrets tune -namespace=sandbox \
  -allowed-response-headers=Last-Modified \
  -allowed-response-headers=Link \
  -allowed-response-headers=Location \
  -allowed-response-headers=Replay-Nonce \
  -max-lease-ttl=43800h \
  -passthrough-request-headers=If-Modified-Since \
  pki

vault write -namespace=sandbox pki/config/acme enabled=true

# cert-manager approle
vault write -namespace=sandbox  auth/approle/role/$BIND_TSIG_CERT_MANAGER_NAME \
  secret_id_ttl=24h \
  token_max_ttl=4h \
  token_ttl=1h \
  token_policies=pki

# external-secret approle
vault write -namespace=sandbox  auth/approle/role/externalsecret \
  secret_id_ttl=24h \
  token_max_ttl=4h \
  token_ttl=1h \
  token_policies=eso

# enable kv
vault secrets enable -namespace=sandbox -path=secret kv-v2

# TODO: add infra credentials
```

## Usage

```sh
export BAO_ADDR=https://vault.sandbox.testplay.io
bao status
bao login -method=userpass username=admin

# TODO: retrieve ssh ca
# TODO: sign host and ssh keys

# TODO: use approle
vault read -namespace=sandbox -field=role_id auth/approle/role/$BIND_TSIG_CERT_MANAGER_NAME/role-id
vault write -force -namespace=sandbox -field=secret_id auth/approle/role/$BIND_TSIG_CERT_MANAGER_NAME/secret-id
vault read -namespace=sandbox -field=role_id auth/approle/role/externalsecret/role-id
vault write -force -namespace=sandbox -field=secret_id auth/approle/role/externalsecret/secret-id

# TODO: add and retrieve secrets
# secret/ is kv-v2: use `kv put`, and write all keys in one call — a
# second `kv put` to the same path replaces the previous data
vault kv put -namespace=sandbox -mount=secret maas/tsig \
  "$BIND_TSIG_CERT_MANAGER_NAME=$BIND_TSIG_CERT_MANAGER_SECRET" \
  "$BIND_TSIG_EXTERNAL_DNS_NAME=$BIND_TSIG_EXTERNAL_DNS_SECRET"

# TODO: retrieve oidc client creds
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
