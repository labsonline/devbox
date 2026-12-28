# Key management

[Cosmian KMS](https://docs.cosmian.com/key_management_system/) is the sandbox's key manager. This guide covers the choices in the [`service/cosmian`](../service/cosmian/README.md) module, how to reach the server, and how to create keys in it with Terraform. The module call itself is in the [infrastructure guide](usage-infra.md#core-stack).

## HSM backend

The KMS keeps its master keys in a PKCS#11 HSM. Pick one with `hsm_backend`.

| Backend    | Where the keys live                                 | Needs                                         |
| ---------- | --------------------------------------------------- | --------------------------------------------- |
| `softhsm2` | A SoftHSM2 token inside the container (the default) | `token_pin`                                   |
| `nethsm`   | A Nitrokey NetHSM over the network                  | The `nethsm` object, and an `amd64` container |

The SoftHSM2 token PIN is fixed once the token exists, and the token lives in a named volume that survives `terraform destroy`. Use SoftHSM2 for local work and a NetHSM when you want keys that never touch the disk of the host. The NetHSM test instance below is only a container on the same host, so it does not give that isolation: it is for trying the `nethsm` backend, and its passphrases land in the Terraform state.

### A NetHSM test instance

Nitrokey publishes a NetHSM test image. The module can run it and provision it, so BIND and NetBird can keep their keys off disk, or so you can try the `nethsm` backend:

```hcl
module "cosmian" {
  source = "git::https://github.com/labsonline/devbox.git//service/cosmian?ref=main"

  # Core KMS inputs: see the infrastructure guide.
  tls           = local.tls
  p12_password  = var.p12_password
  network_label = "com.example.cosmian"

  hsm_backend   = "nethsm"
  deploy_nethsm = true

  nethsm = {
    insecure                 = true # the test instance's certificate is self-signed
    operator_passphrase      = var.nethsm_operator_passphrase
    administrator_passphrase = var.nethsm_administrator_passphrase
    unlock_passphrase        = var.nethsm_unlock_passphrase
    kek                      = "cosmian-kek" # wraps stored keys; created by the provisioner
  }
}
```

The passphrases need 10 to 255 printable characters, with no spaces, quotes, backslashes or `@`. The test instance always creates an operator user named `operator`.

To run only the NetHSM, without a KMS, set `kms_enabled = false`:

```hcl
module "nethsm" {
  source = "git::https://github.com/labsonline/devbox.git//service/cosmian?ref=main"

  kms_enabled   = false
  deploy_nethsm = true
  network_label = "com.example.cosmian"

  nethsm = {
    insecure                 = true
    operator_passphrase      = var.nethsm_operator_passphrase
    administrator_passphrase = var.nethsm_administrator_passphrase
    unlock_passphrase        = var.nethsm_unlock_passphrase
  }
}
```

To reach the test instance through Traefik, add `expose_nethsm` and `domain_name` to that module, and run Traefik on its network:

```hcl
  # In module "nethsm":
  expose_nethsm = true
  domain_name   = "sandbox.example.com"
```

```hcl
module "traefik" {
  source = "git::https://github.com/labsonline/devbox.git//service/traefik?ref=main"

  domain_name = "sandbox.example.com"
  certificate = module.acme.certificate # must cover nethsm.<domain_name>
  kms_ca      = module.certs.ca_bundle  # required, unused without the KMS
  kms_network = module.nethsm.network_name
  docker_gid  = "0" # Docker Desktop; on Linux: stat -c %g /var/run/docker.sock
}
```

On the Apple backend, set `container_backend = "apple"` on both modules, leave out `docker_gid`, and pass `routes = module.nethsm.traefik_routes`. The instance is then on `https://nethsm.sandbox.example.com`. This puts its admin API on your network, protected only by the NetHSM passphrases.

The `nethsm` output then gives the `address` that containers on the Cosmian network use, and the `host_address` for the Docker host. BIND (`dnssec_hsm`) and NetBird (`nethsm`) are not on the Cosmian network, so `address` (`nethsm:8443`) does not resolve from them: give them the host-reachable form, `host.docker.internal:<nethsm_port>`. Do not pass `host_address`: it is `127.0.0.1:<port>`, which is the other container's own loopback. The test instance publishes on the Docker host's loopback only, which Docker Desktop reaches through `host.docker.internal`; on a Linux host, BIND in its default host network mode can use `host_address`, and anything else needs a real NetHSM.

> [!WARNING]
> The NetHSM test image is for testing only. Its certificate is self-signed, and it is not a substitute for a real NetHSM or a hardware-backed one.

## Reach the server

| Endpoint                       | Address                                                                                                                 | Authentication                                   |
| ------------------------------ | ----------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------ |
| Web UI and API through Traefik | `https://kms.<domain_name>`                                                                                             | Password login through the authentication server |
| KMS API on the Docker host     | `https://localhost:9998` (the `api_url` output; with a LAN `bind_address` on Traefik, `https://kms.<domain_name>:9998`) | Password login, or a client certificate          |
| Authentication server admin    | `https://localhost:8443` (the `auth_url` output)                                                                        | On the Docker host only                          |
| KMIP socket through Traefik    | `<domain_name>:5696`                                                                                                    | A client certificate                             |

Client certificates are optional: the KMS trusts the sandbox CA for them but does not require one. The `admin` client certificate from `pki/certs` identifies the HSM administrator, and the other leaves, such as `vault`, identify service users.

Open the UI with a browser that trusts the sandbox CA. The [runbook](runbook.md#trust-the-ca) explains how to trust it.

## Create keys with Terraform

The `cosmian/kms` provider talks to the KMS API. Authenticate it with the `admin` client certificate, and read the connection details from the infra root's `kms` output:

```hcl
data "terraform_remote_state" "infra" {
  backend = "local"
  config  = { path = "${path.module}/../../infra/terraform.tfstate" }
}

locals {
  kms = data.terraform_remote_state.infra.outputs.kms
}

terraform {
  required_providers {
    kms = { source = "cosmian/kms", version = "~> 0.1" }
  }
}

provider "kms" {
  server_url    = local.kms.url
  tls_cert_file = local.kms.cert # CN=admin
  tls_key_file  = local.kms.key
  ca_cert_file  = local.kms.ca
}
```

A key encryption key for another service, readable only by that service's certificate:

```hcl
resource "kms_symmetric_key" "vault" {
  name            = "vault-kek"
  algorithm       = "AES"
  key_length_bits = 256

  lifecycle {
    prevent_destroy = true
  }
}

resource "kms_access_right" "vault" {
  object_uid = kms_symmetric_key.vault.id
  user_id    = "vault" # the CN of the vault client certificate
  operations = ["Encrypt", "Decrypt"]
}
```

The provider creates the key in the pre-active state. Activate it through the KMIP endpoint with the same certificate, once per key:

```hcl
resource "terraform_data" "activate_vault_key" {
  triggers_replace = [kms_symmetric_key.vault.id]

  provisioner "local-exec" {
    environment = {
      SERVER = local.kms.url
      CA     = local.kms.ca
      CERT   = local.kms.cert
      KEY    = local.kms.key
      KEY_ID = kms_symmetric_key.vault.id
    }
    command = <<-EOT
      curl -sS --fail-with-body --cacert "$CA" --cert "$CERT" --key "$KEY" \
        "$SERVER/kmip/2_1" -H 'Content-Type: application/json' \
        -d "{\"tag\":\"Activate\",\"type\":\"Structure\",\"value\":[{\"tag\":\"UniqueIdentifier\",\"type\":\"TextString\",\"value\":\"$KEY_ID\"}]}"
    EOT
  }
}
```

Keep these resources in their own root, `ondemand/kms`, so that adding a key never touches the infra stack. Apply it after the infra root is up:

```bash
cd ondemand/kms
terraform init
terraform apply
```

## An issuing CA and a signing key with Terraform

The same provider creates a CA whose private key stays in the KMS, and the signing key that GnuPG uses for releases. Each gets its own root next to `ondemand/kms`: `ondemand/ca` and `ondemand/gpg`. Both use the `main.tf` and `provider.tf` shown above (the infra state read and the `kms` provider), and each keeps its own state. SSH certificates stay with `ckms`, because the provider has no resource for an SSH CA, a role or a signature.

> [!NOTE]
> The resource arguments below match the schema of provider 0.1.1, the current release, which is narrower than the provider's development documentation: `kms_key_pair` and `kms_certificate` take no `tags` yet, and `kms_certificate` takes the two key IDs and the subject parts. `terraform validate` and `terraform plan` pass for both roots, but they were not applied against a live KMS in this repository's test environment. The steps that the provider does not cover (the activation and the GnuPG tag) are the least tested.

### An issuing CA

`ondemand/ca` creates an EC P-256 key pair and a self-signed CA certificate that is valid for five years. The provider leaves a new key pair pre-active. It activates the private key itself before it certifies, and the KMS refuses to activate a key that is already active, so a `terraform_data` resource activates only the public key of each pair. A certificate without `issuer_private_key_uid` is self-signed; one with it is signed by that key, so `leaves` issues certificates from the CA: each leaf gets its own key pair in the KMS and a certificate that the CA signs.

> [!WARNING]
> Provider 0.1.1 accepts `is_ca` but never sends it to the KMS, so the CA certificate carries no CA basic constraint, and clients, `openssl verify` included, reject the certificates issued from it. Use this root to try out keys that stay in the KMS, not as a CA that anything trusts.

```hcl
variable "leaves" {
  description = "Certificates to issue from the CA: name => subject common name and validity."
  type = map(object({
    cn   = string
    days = optional(number, 90)
  }))
  default = {}
}

# An issuing CA whose private key stays in the KMS.
resource "kms_key_pair" "ca" {
  algorithm       = "EC"
  key_length_bits = 256 # P-256
  name            = "sandbox-issuing-ca"

  lifecycle {
    prevent_destroy = true
  }
}

# The provider activates the private key before it certifies, and the KMS rejects a second Activate:
# only the public key is activated here.
resource "terraform_data" "activate_ca" {
  triggers_replace = [kms_key_pair.ca.private_key_uid, kms_key_pair.ca.public_key_uid]

  provisioner "local-exec" {
    environment = {
      SERVER  = local.kms.url
      CA      = local.kms.ca
      CERT    = local.kms.cert # CN=admin
      KEY     = local.kms.key
      KEY_IDS = kms_key_pair.ca.public_key_uid
    }
    command = <<-EOT
      set -e
      for id in $KEY_IDS; do
        curl -sS --fail-with-body --cacert "$CA" --cert "$CERT" --key "$KEY" \
          "$SERVER/kmip/2_1" -H 'Content-Type: application/json' \
          -d "{\"tag\":\"Activate\",\"type\":\"Structure\",\"value\":[{\"tag\":\"UniqueIdentifier\",\"type\":\"TextString\",\"value\":\"$id\"}]}"
      done
    EOT
  }
}

# Without issuer_private_key_uid the KMS self-signs: this is the CA certificate.
resource "kms_certificate" "ca" {
  depends_on = [terraform_data.activate_ca]

  private_key_uid = kms_key_pair.ca.private_key_uid
  public_key_uid  = kms_key_pair.ca.public_key_uid
  subject_cn      = "Sandbox Issuing CA"
  subject_o       = "Sandbox"
  subject_c       = "CA"
  is_ca           = true
  validity_days   = 1825

  lifecycle {
    prevent_destroy = true
  }
}

# Each leaf has its own key pair in the KMS, and its certificate is signed by the CA's private key.
resource "kms_key_pair" "leaf" {
  for_each = var.leaves

  algorithm       = "EC"
  key_length_bits = 256
  name            = each.key
}

resource "terraform_data" "activate_leaf" {
  for_each = var.leaves

  triggers_replace = [kms_key_pair.leaf[each.key].private_key_uid, kms_key_pair.leaf[each.key].public_key_uid]

  provisioner "local-exec" {
    environment = {
      SERVER  = local.kms.url
      CA      = local.kms.ca
      CERT    = local.kms.cert
      KEY     = local.kms.key
      KEY_IDS = kms_key_pair.leaf[each.key].public_key_uid
    }
    command = <<-EOT
      set -e
      for id in $KEY_IDS; do
        curl -sS --fail-with-body --cacert "$CA" --cert "$CERT" --key "$KEY" \
          "$SERVER/kmip/2_1" -H 'Content-Type: application/json' \
          -d "{\"tag\":\"Activate\",\"type\":\"Structure\",\"value\":[{\"tag\":\"UniqueIdentifier\",\"type\":\"TextString\",\"value\":\"$id\"}]}"
      done
    EOT
  }
}

resource "kms_certificate" "leaf" {
  for_each   = var.leaves
  depends_on = [terraform_data.activate_leaf, kms_certificate.ca]

  private_key_uid        = kms_key_pair.leaf[each.key].private_key_uid
  public_key_uid         = kms_key_pair.leaf[each.key].public_key_uid
  issuer_private_key_uid = kms_key_pair.ca.private_key_uid
  subject_cn             = each.value.cn
  subject_o              = "Sandbox"
  subject_c              = "CA"
  validity_days          = each.value.days
}

output "ca_key_id" {
  value = kms_key_pair.ca.private_key_uid
}

output "ca_certificate_id" {
  value = kms_certificate.ca.id
}

output "leaf_certificate_ids" {
  value = { for name, cert in kms_certificate.leaf : name => cert.id }
}
```

Apply it, then list the certificates to issue. Leaves are meant to be short-lived, so `days` defaults to 90:

```bash
cd ondemand/ca
terraform init
terraform apply
terraform apply -var 'leaves={web={cn="web.sandbox.example.com"}}'
```

The CA key pair and certificate have `prevent_destroy`, so `terraform destroy` stops with an error until you remove that block. The provider returns IDs and no certificate text, so export a certificate with `ckms certificates export`, as in the [runbook](runbook.md#a-ca-held-in-the-kms).

Changing the arguments of a certificate replaces it, and the provider then fails to activate the private key that is already active. Replace the key pair with it, for example `terraform apply -replace='kms_key_pair.leaf["web"]'`.

### A GPG signing key

`ondemand/gpg` creates an RSA key pair, a self-signed certificate for it, and the access rights of the user that signs. Cosmian's [GnuPG integration](https://docs.cosmian.com/key_management_system/integrations/gnupg/smartcard.html) finds the key through a tag: both the private key and the certificate must carry `gnupg-card`. The provider cannot set tags, so the root runs `ckms attributes set` on each of them once they exist. A tag is the vendor attribute `tag`, a JSON array in hex, and the KMS keeps its own system tags in it (`_sk` for a private key, `_cert` for a certificate), so the command writes those back next to `gnupg-card`. `ckms` reads its configuration from `CKMS_CONF`, or `~/.cosmian/ckms.toml`: point it at the server with the `admin` client certificate before you apply.

> [!NOTE]
> The tag step is the least tested part. `ckms` was not run against a live KMS in this repository's test environment, so whether `attributes set` replaces the whole tag attribute, as this command assumes, is not confirmed. If the KMS rejects the call, `terraform apply` stops with its error: tag the two objects another way and apply again.

```hcl
variable "key_length_bits" {
  description = "RSA size of the signing key. Cosmian's guide tested 2048."
  type        = number
  default     = 3072

  validation {
    condition     = contains([2048, 3072, 4096], var.key_length_bits)
    error_message = "key_length_bits must be 2048, 3072 or 4096."
  }
}

variable "validity_days" {
  description = "Validity of the certificate GnuPG reads the key through."
  type        = number
  default     = 365
}

variable "signer_user_id" {
  description = "CN of the client certificate GnuPG presents to the KMS."
  type        = string
  default     = "release-signer"
}

variable "tag" {
  description = "Tag that gnupg-pkcs11-scd's Cosmian library looks for (COSMIAN_PKCS11_GNUPG_KEY_TAG)."
  type        = string
  default     = "gnupg-card"
}

# The signing key for releases, commits and tags. GnuPG reaches it through Cosmian's PKCS#11 library.
resource "kms_key_pair" "gpg" {
  algorithm       = "RSA"
  key_length_bits = var.key_length_bits
  name            = "release-signing"

  lifecycle {
    prevent_destroy = true
  }
}

# The provider activates the private key before it certifies, and the KMS rejects a second Activate:
# only the public key is activated here.
resource "terraform_data" "activate_gpg" {
  triggers_replace = [kms_key_pair.gpg.private_key_uid, kms_key_pair.gpg.public_key_uid]

  provisioner "local-exec" {
    environment = {
      SERVER  = local.kms.url
      CA      = local.kms.ca
      CERT    = local.kms.cert # CN=admin
      KEY     = local.kms.key
      KEY_IDS = kms_key_pair.gpg.public_key_uid
    }
    command = <<-EOT
      set -e
      for id in $KEY_IDS; do
        curl -sS --fail-with-body --cacert "$CA" --cert "$CERT" --key "$KEY" \
          "$SERVER/kmip/2_1" -H 'Content-Type: application/json' \
          -d "{\"tag\":\"Activate\",\"type\":\"Structure\",\"value\":[{\"tag\":\"UniqueIdentifier\",\"type\":\"TextString\",\"value\":\"$id\"}]}"
      done
    EOT
  }
}

# No issuer: the KMS self-signs with the private key, so the certificate and the key keep the same CKA_ID.
resource "kms_certificate" "gpg" {
  depends_on = [terraform_data.activate_gpg]

  private_key_uid = kms_key_pair.gpg.private_key_uid
  public_key_uid  = kms_key_pair.gpg.public_key_uid
  subject_cn      = "release"
  subject_o       = "Sandbox"
  validity_days   = var.validity_days

  lifecycle {
    prevent_destroy = true
  }
}

# The provider cannot set tags, and GnuPG finds the private key and the certificate by tag. Tags are the
# cosmian vendor attribute "tag", a JSON array in hex. The KMS keeps its own system tags (_sk, _cert) in
# it, so they are written back with the new one. ckms reads its configuration from CKMS_CONF.
resource "terraform_data" "tag_gpg" {
  for_each = {
    private_key = { id = kms_key_pair.gpg.private_key_uid, system_tag = "_sk" }
    certificate = { id = kms_certificate.gpg.id, system_tag = "_cert" }
  }

  triggers_replace = [each.value.id, var.tag]

  provisioner "local-exec" {
    environment = {
      ID   = each.value.id
      TAGS = jsonencode([var.tag, each.value.system_tag])
    }
    command = <<-EOT
      ckms attributes set --id "$ID" --vendor-identification cosmian --attribute-name tag \
        --attribute-value "$(printf '%s' "$TAGS" | xxd -p -c0)"
    EOT
  }
}

# GnuPG signs with the private key and reads the public key and the certificate.
resource "kms_access_right" "gpg_private" {
  object_uid = kms_key_pair.gpg.private_key_uid
  user_id    = var.signer_user_id
  operations = ["Get", "Sign"]
}

resource "kms_access_right" "gpg_public" {
  object_uid = kms_key_pair.gpg.public_key_uid
  user_id    = var.signer_user_id
  operations = ["Get", "Export"]
}

resource "kms_access_right" "gpg_certificate" {
  object_uid = kms_certificate.gpg.id
  user_id    = var.signer_user_id
  operations = ["Get", "Export"]
}

output "private_key_id" {
  value = kms_key_pair.gpg.private_key_uid
}

output "public_key_id" {
  value = kms_key_pair.gpg.public_key_uid
}

output "certificate_id" {
  value = kms_certificate.gpg.id
}
```

The signer's client certificate is the one GnuPG presents to the KMS. Its common name must match `signer_user_id`. Apply it, with `ckms` and `xxd` on the `PATH`:

```bash
cd ondemand/gpg
export CKMS_CONF=~/.cosmian/ckms.toml
terraform init
terraform apply -var signer_user_id=release-signer
```

The private key, public key and certificate IDs are outputs. The GnuPG side (the PKCS#11 library, `gnupg-pkcs11-scd`, learning the key and signing) is in the [runbook](runbook.md#gpg-release-signing).

## Beyond keys

The KMS can also hold an issuing CA and the signing key for GPG release signing, both created with Terraform above, and sign SSH certificates, which uses `ckms`, Cosmian's command-line client. The runbook has the day-two steps: [a CA held in the KMS](runbook.md#a-ca-held-in-the-kms), [SSH certificates](runbook.md#ssh-certificates) and [GPG release signing](runbook.md#gpg-release-signing).
