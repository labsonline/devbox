# OpenBao

Configuration reference for [OpenBao](https://openbao.org), the sandbox
secrets manager. This repository no longer runs OpenBao with docker
compose; use these settings and steps to configure an instance deployed
elsewhere, such as with the OpenBao Helm chart on the cluster.

## Keep the data of an existing compose stack

The former stack kept its whole state in two volumes: `openbao_data` (the
vault) and `openbao_tokens` (the SoftHSM token with the unseal keys).
Losing either one loses every secret. On a host that still runs it, stop
the stack and back both up before you remove anything:

```sh
sudo systemctl disable --now cn.openbao.service
BACKUP="$HOME/openbao-backup" # outside this repository
mkdir -p -m 700 "$BACKUP"
docker run --rm -v openbao_data:/data:ro -v openbao_tokens:/tokens:ro \
  -v "$BACKUP:/backup" busybox:1.38.0 \
  sh -c 'umask 077 && tar czf /backup/openbao-volumes.tar.gz -C / data tokens'
```

The archive holds the keys: keep it out of any repository. To restore it
into two new, empty volumes:

```sh
docker run --rm -v openbao_data:/data -v openbao_tokens:/tokens \
  -v "$BACKUP:/backup:ro" busybox:1.38.0 \
  tar xzf /backup/openbao-volumes.tar.gz -C /
```

Treat the archive as a way back, not as a way to move: it can be unsealed
only by a server with the former SoftHSM seal, such as the old stack from
an earlier commit of this repository. The seals in this document cannot
unseal it, and no seal migration is described here.

> [!CAUTION]
> `docker compose down -v` and `docker volume prune --all` delete these
> volumes.

## Server configuration

The former compose stack rendered this `openbao.hcl`, substituting only
`${DOMAIN_NAME}`. Adjust paths and the listener to the deployment. The
`initialize` stanzas enable userpass auth, create a `superuser` policy
and create an admin user whose password comes from
`BAO_INITIAL_ADMIN_PASSWORD`.

The `file` storage backend keeps the whole vault under `/openbao/file`.
Mount durable storage there (a PersistentVolumeClaim on Kubernetes), or
the data is lost when the server is rescheduled.

```hcl
ui = true

api_addr = "https://vault.${DOMAIN_NAME}"
plugin_directory = "/usr/local/lib/openbao/plugins"

storage "file" {
  path = "/openbao/file"
}

listener "tcp" {
  tls_disable = 0
  tls_cert_file = "/openbao/certs/tls.crt"
  tls_key_file  = "/openbao/certs/tls.key"
  address = "[::]:8200"
  cluster_address = "[::]:8201"
  telemetry {
    unauthenticated_metrics_access = "true"
  }
}

# Enable userpass auth
initialize "auth" {
  request "enable-userpass" {
    operation = "update"
    path      = "sys/auth/userpass"
    data = {
      type = "userpass"
    }
  }
}

# Create an admin policy
initialize "policy" {
  request "superuser-policy" {
    operation = "update"
    path      = "sys/policies/acl/superuser"
    data = {
      policy = "path \"*\" { capabilities = [\"create\",\"read\",\"update\",\"delete\",\"list\",\"sudo\"] }"
    }
  }
}

# Create admin user with password from env var (or swap to file source)
initialize "identity" {
  request "admin-user" {
    operation = "update"
    path      = "auth/userpass/users/admin"
    data = {
      password = {
        eval_type   = "string"
        eval_source = "env"
        env_var     = "BAO_INITIAL_ADMIN_PASSWORD"
        require_present = true
      }
      token_policies = ["superuser"]
    }
  }
}
```

The server evaluates `initialize` at its first start, so set
`BAO_INITIAL_ADMIN_PASSWORD` in the server's own environment before that,
for example from a Kubernetes Secret. Startup fails without it.

## Seal

Configure exactly one auto-unseal stanza:

- `seal "kmip"` against [Cosmian KMS](COSMIAN.md) on port `5696`, with
  an AES-GCM or RSA-OAEP key and a client certificate the KMS trusts.
  `tools/kmip_probe.py` checks that a KMIP server offers what the seal
  needs.
- `seal "pkcs11"` against a NetHSM with the NetHSM PKCS#11 library
  (`key_label = "bao-root-rsa"`, `slot = "0"`). The `nethsm-only`
  profile of the [Cosmian stack](COSMIAN.md) creates that key on a test
  instance.

## Setting up the vault

These steps read policy and template files from a separate `modules/config`
checkout (`$CONFIG`), which is not part of this repository.

This repository does not deploy OpenBao or create a DNS record for it. Set
`BAO_ADDR` below to the address of your own server.

### SSH

```sh
WORKSPACE="$HOME/workspace"
CONFIG="$WORKSPACE/modules/config"

SSH="pki/ssh"
PKI=pki

export BAO_ADDR="https://<openbao host>:8200"     # your OpenBao server
export VAULT_ADDR="$BAO_ADDR"                     # read by the vault CLI
export BAO_INITIAL_ADMIN_PASSWORD="<admin password>" # set at initialization
source config/bind/bind.env

# generate ssh ca
mkdir -p $SSH
ssh-keygen -t ed25519 -f $SSH/ca -C "Sandbox SSH CA" -N ""

# login to openbao
vault login -method=userpass username=admin password="$BAO_INITIAL_ADMIN_PASSWORD"

# create sandbox namespace
vault namespace create sandbox

# configure policies
vault policy write -namespace=sandbox admin $CONFIG/policy/vault/admin.hcl
vault policy write -namespace=sandbox auth $CONFIG/policy/vault/auth.hcl
vault policy write -namespace=sandbox eso $CONFIG/policy/vault/eso.hcl
vault policy write -namespace=sandbox oidc $CONFIG/policy/vault/oidc.hcl
vault policy write -namespace=sandbox pki $CONFIG/policy/vault/pki.hcl
vault policy write -namespace=sandbox ssh $CONFIG/policy/vault/ssh.hcl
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
  password="$BAO_INITIAL_ADMIN_PASSWORD"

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
  template=@$CONFIG/vault/oidc.hcl \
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
```

## Usage

```sh
export BAO_ADDR="https://<openbao host>:8200" # your OpenBao server
bao status
bao login -method=userpass username=admin

# TODO: retrieve ssh ca
# TODO: sign host and ssh keys

# use approle
vault read -namespace=sandbox -field=role_id auth/approle/role/externalsecret/role-id
vault write -force -namespace=sandbox -field=secret_id auth/approle/role/externalsecret/secret-id

# add and retrieve secrets
# secret/ is kv-v2: use `kv put`, and write all keys in one call — a
# second `kv put` to the same path replaces the previous data
vault kv put -namespace=sandbox -mount=secret maas/tsig \
  "$BIND_TSIG_CERT_MANAGER_NAME=$BIND_TSIG_CERT_MANAGER_SECRET" \
  "$BIND_TSIG_EXTERNAL_DNS_NAME=$BIND_TSIG_EXTERNAL_DNS_SECRET"

# TODO: retrieve oidc client creds
```
