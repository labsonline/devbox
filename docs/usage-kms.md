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

The passphrases need at least 10 characters and no quotes or backslashes. The test instance always creates an operator user named `operator`.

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

The `nethsm` output then gives the `address` that containers on the Cosmian network use, and the `host_address` for the Docker host. BIND (`dnssec_hsm`) and NetBird (`nethsm`) are not on the Cosmian network, so `address` (`nethsm:8443`) does not resolve from them: give them the host-reachable form, such as `host.docker.internal:<port>` or the `host_address`.

> [!WARNING]
> The NetHSM test image is for testing only. Its certificate is self-signed, and it is not a substitute for a real NetHSM or a hardware-backed one.

## Reach the server

| Endpoint                       | Address                                          | Authentication                                   |
| ------------------------------ | ------------------------------------------------ | ------------------------------------------------ |
| Web UI and API through Traefik | `https://kms.<domain_name>`                      | Password login through the authentication server |
| KMS API on the Docker host     | `https://localhost:9998` (the `api_url` output)  | Password login, or a client certificate          |
| Authentication server admin    | `https://localhost:8443` (the `auth_url` output) | On the Docker host only                          |
| KMIP socket through Traefik    | `<domain_name>:5696`                             | A client certificate                             |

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
> The resource arguments below match the schema of provider 0.1.1, the current release, which is narrower than the provider's development documentation: `kms_key_pair` and `kms_certificate` take no `tags` yet, and `kms_certificate` takes the two key IDs and the subject parts. `terraform validate` and `terraform plan` pass for both roots, but they were not applied against a live KMS in this repository's test environment. The steps that are not covered by the provider (activation, the GnuPG tag) are the least tested.

### An issuing CA

`ondemand/ca` creates an EC P-256 key pair and a self-signed CA certificate that is valid for five years. The provider leaves a new key pre-active and needs the signing key active when it certifies, so a `terraform_data` resource activates both keys of each pair first, as for the vault key above. A certificate without `issuer_private_key_uid` is self-signed; one with it is signed by that key, so `leaves` issues certificates from the CA: each leaf gets its own key pair in the KMS and a certificate that the CA signs.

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

# The provider creates keys as PreActive and cannot activate them, and it needs the signing key active.
resource "terraform_data" "activate_ca" {
  triggers_replace = [kms_key_pair.ca.private_key_uid, kms_key_pair.ca.public_key_uid]

  provisioner "local-exec" {
    environment = {
      SERVER  = local.kms.url
      CA      = local.kms.ca
      CERT    = local.kms.cert # CN=admin
      KEY     = local.kms.key
      KEY_IDS = "${kms_key_pair.ca.private_key_uid} ${kms_key_pair.ca.public_key_uid}"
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
      KEY_IDS = "${kms_key_pair.leaf[each.key].private_key_uid} ${kms_key_pair.leaf[each.key].public_key_uid}"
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

The CA key pair and certificate have `prevent_destroy`, so `terraform destroy` stops with an error until you remove that block. Export a certificate and verify the chain with `ckms certificates export` and `openssl verify`, as in the [runbook](runbook.md#a-ca-held-in-the-kms), because the provider returns IDs and no certificate text.

### A GPG signing key

`ondemand/gpg` creates an RSA key pair, a self-signed certificate for it, and the access rights of the user that signs. Cosmian's [GnuPG integration](https://docs.cosmian.com/key_management_system/integrations/gnupg/smartcard.html) finds the key through a tag: both the private key and the certificate must carry `gnupg-card`. The provider cannot set tags, so `tag.sh` adds the tag over KMIP after the resources exist. It reads the tags the object already has and adds `gnupg-card` to them, because the KMS keeps its own system tags (such as `_sk` for a private key) in the same attribute.

Only the tag is set this way. The activation and the tag script were exercised against a fake KMS that answers the KMIP calls, which checks the script's logic and the shape of the requests, not the KMS's reaction. The `SetAttribute` request follows the KMIP JSON examples in Cosmian's documentation; if your KMS version rejects it, the apply stops with the KMS's error. Set the tag another way, for example with `ckms attributes set` and the vendor attribute `tag` (`--vendor-identification cosmian --attribute-name tag`, whose value is the hex of a JSON array of tags), and run the apply again.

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

# The provider creates keys as PreActive and cannot activate them, and it needs the signing key active.
resource "terraform_data" "activate_gpg" {
  triggers_replace = [kms_key_pair.gpg.private_key_uid, kms_key_pair.gpg.public_key_uid]

  provisioner "local-exec" {
    environment = {
      SERVER  = local.kms.url
      CA      = local.kms.ca
      CERT    = local.kms.cert # CN=admin
      KEY     = local.kms.key
      KEY_IDS = "${kms_key_pair.gpg.private_key_uid} ${kms_key_pair.gpg.public_key_uid}"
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

# The provider cannot set tags, and GnuPG finds the private key and the certificate by tag.
resource "terraform_data" "tag_gpg" {
  for_each = {
    private_key = kms_key_pair.gpg.private_key_uid
    certificate = kms_certificate.gpg.id
  }

  triggers_replace = [each.value, var.tag]

  provisioner "local-exec" {
    command = "${path.module}/tag.sh ${each.value} ${var.tag}"
    environment = {
      SERVER = local.kms.url
      CA     = local.kms.ca
      CERT   = local.kms.cert # CN=admin
      KEY    = local.kms.key
    }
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

`tag.sh` needs `curl`, `jq` and `xxd`:

```bash
#!/usr/bin/env bash
# Add a tag to a KMS object over KMIP, keeping the tags it already has (the KMS adds its own, such
# as _sk for a private key and _cert for a certificate, in the same attribute).
# usage: SERVER=... CA=... CERT=... KEY=... tag.sh <object-id> <tag>
set -Eeuo pipefail

kmip() {
  curl -sS --fail-with-body --cacert "${CA}" --cert "${CERT}" --key "${KEY}" \
    "${SERVER}/kmip/2_1" -H 'Content-Type: application/json' -d "$1"
}

main() {
  local id="$1" tag="$2" current hex tags updated
  current="$(kmip "$(jq -nc --arg id "${id}" '{tag: "GetAttributes", type: "Structure", value: [
    {tag: "UniqueIdentifier", type: "TextString", value: $id},
    {tag: "AttributeReference", type: "Structure", value: []}]}')")"

  # The tags are the cosmian vendor attribute "tag": a JSON array of strings, hex encoded.
  hex="$(jq -r '[.. | objects | select(.tag == "VendorAttributes" and (.value | type) == "array")
    | .value | map({key: .tag, value: .value}) | from_entries
    | select(.AttributeName == "tag") | .AttributeValue] | first // empty' <<<"${current}")"
  tags="$(printf '%s' "${hex}" | xxd -r -p)"
  tags="${tags:-[]}"

  if jq -e --arg t "${tag}" 'index($t)' <<<"${tags}" >/dev/null; then
    echo "${id} already has the tag ${tag}"
    return 0
  fi
  updated="$(jq -c --arg t "${tag}" '. + [$t]' <<<"${tags}")"
  hex="$(printf '%s' "${updated}" | xxd -p -c0 | tr 'a-f' 'A-F')"

  kmip "$(jq -nc --arg id "${id}" --arg hex "${hex}" '{tag: "SetAttribute", type: "Structure", value: [
    {tag: "UniqueIdentifier", type: "TextString", value: $id},
    {tag: "NewAttribute", type: "Structure", value: [
      {tag: "VendorAttribute", type: "Structure", value: [
        {tag: "VendorIdentification", type: "TextString", value: "cosmian"},
        {tag: "AttributeName", type: "TextString", value: "tag"},
        {tag: "AttributeValue", type: "ByteString", value: $hex}]}]}]}')" >/dev/null
  echo "${id} tagged ${tag}"
}

main "$@"
```

The signer's client certificate is the one GnuPG presents to the KMS. Its common name must match `signer_user_id`. Apply it:

```bash
cd ondemand/gpg
terraform init
terraform apply -var signer_user_id=release-signer
```

The private key, public key and certificate IDs are outputs. The GnuPG side (the PKCS#11 library, `gnupg-pkcs11-scd`, learning the key and signing) is in the [runbook](runbook.md#gpg-release-signing).

## Beyond keys

The KMS can also hold an issuing CA and the signing key for GPG release signing, both created with Terraform above, and sign SSH certificates, which uses `ckms`, Cosmian's command-line client. The runbook has the day-two steps: [a CA held in the KMS](runbook.md#a-ca-held-in-the-kms), [SSH certificates](runbook.md#ssh-certificates) and [GPG release signing](runbook.md#gpg-release-signing).
