# service/cosmian

**Module:** `service/cosmian`
**Source:** `git::https://github.com/labsonline/devbox.git//service/cosmian?ref=main`
**Requires:** Terraform >= 1.5; `external` ~> 2.3; `tls` ~> 4.0; `docker` ~> 4.7

## Description

Runs [Cosmian KMS](https://docs.cosmian.com/key_management_system/) as the sandbox's key manager. The KMS stores its master keys in a PKCS#11 HSM: SoftHSM2 inside the container by default, or a Nitrokey NetHSM over the network.

Authentication goes through Cosmian's authentication server (`cosmian-auth`), which runs as a second container and is wired into the KMS as its `auth_verifier` for the `kms` realm. Users sign in with a password, in the web UI and through the API. Client certificates are optional: the KMS trusts the CA for them, so mTLS clients, such as the `admin` HSM administrator, still work, but nothing requires one. The KMS listens on port 9998 (REST and KMIP over HTTPS), and Traefik serves it on `kms.<domain_name>`, with the authentication server on port 8443.

The module can also run in a NetHSM-only mode (`kms_enabled = false` with `deploy_nethsm = true`). That starts only a Nitrokey NetHSM test instance, which the [BIND](../bind/README.md) and [NetBird](../netbird/README.md) modules use to keep their keys off disk.

Everything runs through the shared [container modules](../../container/README.md), so `container_backend = "apple"` runs the same stack on Apple's `container` CLI.

## Usage

```hcl
module "cosmian" {
  source = "git::https://github.com/labsonline/devbox.git//service/cosmian?ref=main"

  tls = {
    ca          = module.certs.ca_bundle
    server_cert = module.certs.certificates["cosmian"].cert
    server_key  = module.certs.certificates["cosmian"].key
    client_cert = module.certs.certificates["cosmian_client"].cert
    client_key  = module.certs.certificates["cosmian_client"].key
    auth_cert   = module.certs.certificates["cosmian_auth"].cert
    auth_key    = module.certs.certificates["cosmian_auth"].key
  }

  token_pin     = var.token_pin
  p12_password  = var.p12_password
  domain_name   = "sandbox.example.com"
  network_label = "com.example.cosmian"
}
```

To add a NetHSM test instance for BIND and NetBird, set `deploy_nethsm` and the `nethsm` object. Both services read the `nethsm` output.

```hcl
module "cosmian" {
  source = "git::https://github.com/labsonline/devbox.git//service/cosmian?ref=main"

  kms_enabled   = false # NetHSM only
  deploy_nethsm = true
  network_label = "com.example.cosmian"

  nethsm = {
    insecure                 = true # self-signed test instance
    operator_passphrase      = var.nethsm_operator_passphrase
    administrator_passphrase = var.nethsm_administrator_passphrase
    unlock_passphrase        = var.nethsm_unlock_passphrase
  }
}
```

To reach the test instance through [Traefik](../traefik/README.md), also set `expose_nethsm = true` and `domain_name`. Traefik then serves it on `https://nethsm.<domain_name>` with its own certificate.

## Inputs

| Name                           | Type     | Default          | Required | Description                                                                                                                                                                                                                                                                                                                                                                                                |
| ------------------------------ | -------- | ---------------- | -------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `cosmian_image_tag`            | `string` | `"5.30.0"`       | No       | Cosmian KMS image tag.                                                                                                                                                                                                                                                                                                                                                                                     |
| `auth_image_tag`               | `string` | `"0.5.0"`        | No       | Cosmian authentication server image tag.                                                                                                                                                                                                                                                                                                                                                                   |
| `tls`                          | `object` | `null`           | No       | PEM content: `ca`, `server_cert`, `server_key`, `client_cert`, `client_key` (CN=admin, the HSM admin), `auth_cert` and `auth_key` (authentication server; SAN `cosmian-auth` and `localhost`). The CA must verify the server and client certificates. Required when `kms_enabled`. Sensitive.                                                                                                              |
| `token_pin`                    | `string` | `null`           | No       | SoftHSM2 token PIN. Required when hsm_backend is softhsm2; fixed once the token exists. Sensitive.                                                                                                                                                                                                                                                                                                         |
| `p12_password`                 | `string` | `null`           | No       | Password of the PKCS#12 bundles. Required when kms_enabled. Sensitive.                                                                                                                                                                                                                                                                                                                                     |
| `hsm_backend`                  | `string` | `"softhsm2"`     | No       | HSM behind the KMS: `softhsm2` (a token inside the container) or `nethsm` (a Nitrokey NetHSM; its PKCS#11 library is x86_64 only, so the container runs as linux/amd64).                                                                                                                                                                                                                                   |
| `kms_enabled`                  | `bool`   | `true`           | No       | false skips the KMS and its authentication server. With deploy_nethsm this is the nethsm-only mode: just a NetHSM test instance, for services such as bind and netbird.                                                                                                                                                                                                                                    |
| `deploy_nethsm`                | `bool`   | `false`          | No       | Run a NetHSM test instance (nitrokey/nethsm, amd64) and a provisioner that provisions and unlocks it. Its certificate is self-signed.                                                                                                                                                                                                                                                                      |
| `nethsm_image_tag`             | `string` | see code         | No       | Tag of the nitrokey/nethsm image (test images only). The default is the testing build of 2026-12-09.                                                                                                                                                                                                                                                                                                       |
| `nethsm_provisioner_image_tag` | `string` | `"8.24.0"`       | No       | Image tag of the container that provisions and unlocks the NetHSM test instance.                                                                                                                                                                                                                                                                                                                           |
| `nethsm_port`                  | `number` | `8444`           | No       | Port of the test instance, published on 127.0.0.1 of the Docker host. Not 8443, which the kms-auth entrypoint publishes.                                                                                                                                                                                                                                                                                   |
| `expose_nethsm` | `bool` | `false` | No | Route `nethsm.<domain_name>` through Traefik to the test instance. Needs `deploy_nethsm` and `domain_name`. |
| `nethsm`                       | `object` | `null`           | No       | NetHSM connection and credentials, required for `hsm_backend = "nethsm"` and `deploy_nethsm`. Fields: `address`, `sha256_fingerprints`, `insecure` (needed for the self-signed test instance), `operator_username`, `operator_passphrase`, `administrator_passphrase` and `unlock_passphrase` (test instance only), `kek` and `kek_wrap_alg` (an RSA key on the NetHSM that wraps stored keys). Sensitive. |
| `domain_name`                  | `string` | `null`           | No       | Set to route kms.<domain> through Traefik, and nethsm.<domain> with expose_nethsm.                                                                                                                                                                                                                                                                                                                                                                 |
| `network_name`                 | `string` | `"cosmian"`      | No       | Docker network, required with domain_name.                                                                                                                                                                                                                                                                                                                                                                 |
| `network_label`                | `string` | -                | Yes      | Key of the label put on the Docker network (value "managed"), so Traefik can find it.                                                                                                                                                                                                                                                                                                                      |
| `container_backend`            | `string` | `"docker"`       | No       | Container backend: docker (the Docker API) or apple (Apple's container CLI, macOS).                                                                                                                                                                                                                                                                                                                        |

## Outputs

| Name             | Description                                                                                                                                                   |
| ---------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `container_name` | Name of the KMS container, null when `kms_enabled` is false.                                                                                                  |
| `unsupported`    | Settings the container backend cannot honour (empty on Docker); see the container/run module.                                                                 |
| `network_name`   | Name of the Docker network the services share.                                                                                                                |
| `server_url`     | Public URL `https://kms.<domain_name>`, null without `domain_name`.                                                                                           |
| `api_url`        | KMS REST and KMIP-over-HTTPS endpoint, on the host through Traefik's kms-mtls entrypoint (TLS passthrough; nothing is published by the KMS container itself). |
| `auth_url`       | Authentication server admin API, on the host through Traefik's kms-auth entrypoint (TLS passthrough; nothing is published by the container itself).           |
| `nethsm`         | The test instance, for services that use a NetHSM (bind, netbird). null unless deploy_nethsm. Its `url` is the Traefik route, null without `expose_nethsm`.                                                                 |
| `traefik_routes` | Traefik labels and the container that serves them, for Traefik's file provider on the apple container backend.                                                |

## Resources Created

- `data.external.network` (data source)
- `terraform_data.checks`
- `tls_private_key.session`
- `module.kms_image`
- `module.network`
- `module.kms_volume`
- `module.auth_setup_image`
- `module.auth_image`
- `module.auth_volume`
- `module.auth_setup`
- `module.auth`
- `module.kms`
- `module.nethsm_image`
- `module.nethsm_provisioner_image`
- `module.nethsm_volume`
- `module.nethsm`
- `module.nethsm_provisioner`

## Notes

- Preconditions fail the plan early: `tls` and `p12_password` are required with the KMS, `token_pin` with SoftHSM2, `nethsm` with the NetHSM backend or test instance, and the test instance needs `nethsm.insecure` or `nethsm.sha256_fingerprints` because its certificate is self-signed.
- `token_pin`, `p12_password` and the NetHSM passphrases are written into the KMS configuration, so they must be printable characters without quotes, backslashes or spaces; the module checks this at plan time.
- The private keys (`server.key`, `client.key`, and the authentication server keys) are uploaded with mode 0600 and owned by the service user on the Apple backend. The Docker provider cannot set a mode or owner on an upload, so there they are root-owned 0644 inside the container. On Apple the keys are also part of the derived image layers, and every secret passed through this module is kept in the Terraform state: protect the state backend and the local image store like the keys themselves.
- The SoftHSM2 token PIN is fixed once the token exists. Changing `token_pin` later does not re-initialise the token.
- The KMS, authentication and NetHSM data live in named volumes with `prevent_destroy`. `terraform destroy` stops at them on purpose; see the runbook's teardown section.
- Password login comes from the authentication server, not from Traefik: Traefik passes the TLS through unchanged. The server's own certificate is `tls.auth_cert`.
- The authentication server's admin API (`auth_url`) and the KMS API (`api_url`) are reached on the host through Traefik's `kms-auth` and `kms-mtls` entrypoints; the containers publish no ports themselves.
- On the first start of the SoftHSM2 variant the entrypoint runs the KMS once and creates the key-encryption key `hsm::<slot>::master-kek` inside the HSM through the KMS's KMIP JSON API (`POST /kmip/2_1`, with the `admin` client certificate), using `files/create_kek.py` on the image's Python 3 and the standard library. It first looks the key up, so an interrupted first start can be repeated. The request shape follows the Cosmian KMS documentation; the existence lookup has not been run against a live KMS.
- `nethsm.kek_wrap_alg` becomes `key_encryption_key_wrapping_algorithm` in the rendered `kms.toml`.
- `expose_nethsm` puts the test instance's admin API on Traefik's HTTPS port, which listens on every interface, so only the NetHSM passphrases protect it from your network. The direct port on `127.0.0.1:<nethsm_port>` stays.
- The `unsupported` output merges the container module's list of settings the Apple backend dropped, across the KMS, authentication and NetHSM containers.
- The Traefik entrypoints and the `cosmian@file` transport used by the routes are defined by the [Traefik module](../traefik/README.md); without it the KMS is reachable only on the Docker host ports.
- The KEK client has unit tests against a fake server: `uv run python -m unittest discover -s service/cosmian/files` from the repository root.
- On the Apple backend the module hands its Traefik labels to the [Traefik module](../traefik/README.md) through `traefik_routes`, because Apple's `container` has no Docker label discovery.
