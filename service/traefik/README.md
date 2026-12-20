# service/traefik

**Module:** `service/traefik`
**Source:** `git::https://github.com/labsonline/devbox.git//service/traefik?ref=main`
**Requires:** Terraform >= 1.4; `docker` ~> 4.7

## Description

Runs [Traefik](https://traefik.io/) as the sandbox's edge proxy. It terminates TLS with the wildcard certificate from [`pki/acme`](../../pki/acme/README.md), redirects HTTP to HTTPS, and passes the Cosmian KMS ports through: mTLS on 9998, KMIP on 5696 and the authentication server on 8443. A server transport trusts the KMS CA, so Traefik can verify the KMS server certificate. Long-lived gRPC streams have their timeouts disabled.

On the `docker` backend Traefik discovers services from container labels through the Docker socket. Apple's `container` has no Docker socket, so on the `apple` backend the same labels arrive through `routes`, and Traefik reads them from its file provider.

## Usage

```hcl
module "traefik" {
  source = "git::https://github.com/labsonline/devbox.git//service/traefik?ref=main"

  domain_name     = "sandbox.example.com"
  certificate     = module.acme.certificate
  kms_ca          = module.certs.ca_bundle
  kms_network     = module.cosmian.network_name
  netbird_network = one(module.optional[*].netbird_network)
  netbird_address = one(module.optional[*].netbird_address)
  docker_gid      = "0" # Docker Desktop; on Linux: stat -c %g /var/run/docker.sock
}
```

On the Apple backend, set `container_backend = "apple"` and pass the Cosmian and NetBird `traefik_routes` outputs through `routes`:

```hcl
routes = merge(module.cosmian.traefik_routes, module.netbird.traefik_routes)
```

## Inputs

| Name                | Type          | Default     | Required | Description                                                                                                                                            |
| ------------------- | ------------- | ----------- | -------- | ------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `docker_gid`        | `string`      | -           | Yes      | docker group id on the target host: stat -c %g /var/run/docker.sock                                                                                    |
| `image_tag`         | `string`      | `"v3.6"`    | No       | Traefik image tag.                                                                                                                                     |
| `domain_name`       | `string`      | -           | Yes      | Base domain. Routes are `kms.<domain_name>` and `vpn.<domain_name>`.                                                                                   |
| `certificate`       | `object`      | -           | Yes      | Wildcard certificate and key, the `certificate` output of `pki/acme`. It must cover `kms.<domain_name>` and `vpn.<domain_name>`. Sensitive. Sensitive. |
| `kms_network`       | `string`      | -           | Yes      | Docker network of the Cosmian KMS, the `network_name` output of the Cosmian module.                                                                    |
| `kms_ca`            | `string`      | -           | Yes      | PEM of the CA that signed Cosmian's server certificate.                                                                                                |
| `kms_server_name`   | `string`      | `"cosmian"` | No       | A SAN of Cosmian's server certificate.                                                                                                                 |
| `netbird_network`   | `string`      | `null`      | No       | Docker network of NetBird, the `network_name` output of the NetBird module. `null` leaves NetBird out.                                                 |
| `netbird_address`   | `string`      | `null`      | No       | Fixed address NetBird trusts as its reverse proxy.                                                                                                     |
| `container_backend` | `string`      | `"docker"`  | No       | Container backend: docker (the Docker API) or apple (Apple's container CLI, macOS).                                                                    |
| `routes`            | `map(object)` | `{}`        | No       | Services behind Traefik, for the apple backend (docker discovers them from labels).                                                                    |
| `http_port`         | `number`      | `80`        | No       | Host port for HTTP. Below 1024 needs root on macOS. Redirects still point at the websecure entrypoint's own port.                                      |
| `https_port`        | `number`      | `443`       | No       | Host port for HTTPS. Below 1024 needs root on macOS.                                                                                                   |

## Outputs

| Name             | Description                    |
| ---------------- | ------------------------------ |
| `container_name` | Name of the Traefik container. |

## Resources Created

- `module.image`
- `module.traefik`

## Notes

- `kms_ca` must be the CA that signed Cosmian's server certificate, which is the `ca_bundle` of [`pki/certs`](../../pki/certs/README.md). `kms_server_name` must be one of that certificate's SANs.
- Ports below 1024 need root on macOS. Set `http_port` and `https_port` to higher values for an unprivileged run; redirects follow the HTTPS port.
- `docker_gid` is ignored by the Apple backend, which mounts no socket. `netbird_address` is not applied there either.
