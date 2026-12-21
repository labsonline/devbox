# service/netbird

**Module:** `service/netbird`
**Source:** `git::https://github.com/labsonline/devbox.git//service/netbird?ref=main`
**Requires:** Terraform >= 1.5; `external` ~> 2.3; `docker` ~> 4.7

## Description

Runs a self-hosted [NetBird](https://netbird.io/) management stack: the combined server (management, signal and relay) and the dashboard, served at `vpn.<domain_name>` through [Traefik](../traefik/README.md). A setup container hands the data volume to the server user, and the server configuration is uploaded into the server container. STUN listens on `stun_port` over UDP.

By default the store encryption key is the `encryption_key` input. With the opt-in `nethsm` object, the key is instead wrapped by an AES key held on a NetHSM. When the init step generates the key (`generate_store_key = true`), its plaintext never reaches the state, the uploaded configuration or a disk. A key you supply as `encryption_key` is imported, and is stored in plaintext in the state and in the init container's environment.

## Usage

```hcl
module "netbird" {
  source = "git::https://github.com/labsonline/devbox.git//service/netbird?ref=main"

  domain_name    = "sandbox.example.com"
  subnet         = "172.30.0.0/24"
  network_label  = "com.example.netbird"
  auth_secret    = var.auth_secret
  encryption_key = var.encryption_key
}
```

Generate the secrets once, for example `openssl rand -base64 32`, and keep them in `TF_VAR_auth_secret` and `TF_VAR_encryption_key`.

## Inputs

| Name                  | Type     | Default      | Required | Description                                                                                                                                                                                                                                                                    |
| --------------------- | -------- | ------------ | -------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `domain_name`         | `string` | -            | Yes      | Base domain. NetBird is served at `vpn.<domain_name>`.                                                                                                                                                                                                                         |
| `auth_secret`         | `string` | -            | Yes      | Shared secret for the relay authentication. Sensitive.                                                                                                                                                                                                                         |
| `encryption_key`      | `string` | `null`       | No       | base64 of 32 bytes. Changing it orphans the existing store. Sensitive.                                                                                                                                                                                                         |
| `generate_store_key`  | `bool`   | `false`      | No       | Allow nethsm without encryption_key, so the init step generates a random store key.                                                                                                                                                                                            |
| `nethsm`              | `object` | `null`       | No       | Opt-in: keep the store encryption key wrapped by an AES key on a NetHSM. Fields: `address`, `ca_cert`, `insecure`, operator and administrator credentials, `key_id` (default `netbird-store`, created when missing). With this set, `encryption_key` is not needed. Sensitive. |
| `server_image_tag`    | `string` | `"0.85.1"`   | No       | Tag of the netbirdio/netbird-server image.                                                                                                                                                                                                                                     |
| `dashboard_image_tag` | `string` | `"v2.102.1"` | No       | Tag of the netbirdio/dashboard image.                                                                                                                                                                                                                                          |
| `network_name`        | `string` | `"netbird"`  | No       | Name of the network NetBird and Traefik share.                                                                                                                                                                                                                                 |
| `network_label`       | `string` | -            | Yes      | Key of the label put on the network (value "managed"), which marks it as owned by this module.                                                                                                                                                                                 |
| `subnet`              | `string` | -            | Yes      | Subnet of the network. Traefik takes host number 10.                                                                                                                                                                                                                           |
| `stun_port`           | `number` | `3478`       | No       | UDP port of the STUN server, published on the host.                                                                                                                                                                                                                            |
| `container_backend`   | `string` | `"docker"`   | No       | Container backend: docker (the Docker API) or apple (Apple's container CLI, macOS).                                                                                                                                                                                            |

## Outputs

| Name             | Description                                                                                                    |
| ---------------- | -------------------------------------------------------------------------------------------------------------- |
| `management_url` | URL of the management API, `https://vpn.<domain_name>`.                                                        |
| `dashboard_url`  | URL of the dashboard.                                                                                          |
| `network_name`   | Name of the network.                                                                                           |
| `trusted_proxy`  | Address Traefik must use on the NetBird network.                                                               |
| `traefik_routes` | Traefik labels and the container that serves them, for Traefik's file provider on the apple container backend. |
| `unsupported`    | Settings the chosen container backend ignores, such as restart and no-new-privileges on apple.                 |

## Resources Created

- `data.external.network` (data source)
- `terraform_data.checks`
- `module.setup_image`
- `module.server_image`
- `module.server_hsm_image`
- `module.dashboard_image`
- `module.network`
- `module.data_volume`
- `module.setup`
- `module.hsm_init`
- `module.server`
- `module.dashboard`

## Notes

- Changing `encryption_key` orphans the existing store. Treat it as fixed once the server has started.
- Traefik takes host number 10 of `subnet`. Pass `trusted_proxy` to the Traefik module as `netbird_address`, and `network_name` as `netbird_network`.
- The module does not create setup keys or peers. Log in at the dashboard to create them.
- Enabling `nethsm` without `encryption_key` makes the init step generate a new store key. On a deployment that already holds data under another key, that orphans the data, and a generated key cannot be recovered if the HSM is lost, so the plan fails unless `generate_store_key = true`. To migrate, pass the current key as `encryption_key` once: the init step wraps it. When you then drop it from your variables, set `generate_store_key = true`; the init step keeps the wrapped key and generates nothing.
- The init container is one-shot. Its environment (with the administrator passphrase and a supplied store key) is kept in the Terraform state on both backends. On `docker` the exited container also stays on the host, where `docker inspect` shows it; on `apple` it is removed when it exits. It runs with every capability dropped, a read-only root and, on `docker`, `no-new-privileges`.
- The `apple` backend has no restart policy, `no-new-privileges` or log rotation: see the `unsupported` output.
- The server container gets the operator credentials only. The init step looks the AES key up first and creates it only on a 404; any other answer (bad credentials, TLS, 5xx) stops it. The curl credential file lives in the server's `/run/netbird` tmpfs and is removed before the server starts.
- NetHSM usernames and passphrases must not contain control characters, quotes or backslashes.
- Finish the first-run setup at the dashboard right after the first apply: until an owner account exists, do not expose the host to people who should not create it.
- `subnet` is fixed once the network exists: a later change is not applied to it, while `trusted_proxy` does change. With a network the module did not create, `subnet` must match that network.
- On the `apple` backend Traefik cannot take a fixed address, so `trusted_proxy` does not match it.
- The plan runs `scripts/network-check.sh`, which needs `bash` and the `docker` CLI, or the `container` CLI and `yq` on the `apple` backend.
