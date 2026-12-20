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

## Beyond keys

The KMS can also hold an issuing CA, sign SSH certificates, and back GPG release signing. Those use `ckms`, Cosmian's command-line client, and are in the [runbook](runbook.md#on-demand): [a CA held in the KMS](runbook.md#a-ca-held-in-the-kms), [SSH certificates](runbook.md#ssh-certificates) and [GPG release signing](runbook.md#gpg-release-signing).
