# service/traefik

**Module:** `service/traefik`
**Source:** `git::https://github.com/labsonline/devbox.git//service/traefik?ref=main`
**Requires:** Terraform >= 1.5; `docker` ~> 4.7

## Description

Runs [Traefik](https://traefik.io/) as the sandbox's edge proxy. It terminates TLS with the wildcard certificate from [`pki/acme`](../../pki/acme/README.md), redirects HTTP to HTTPS, and passes the Cosmian KMS ports through: mTLS on 9998, KMIP on 5696 and the authentication server on 8443. A server transport trusts the KMS CA, so Traefik can verify the KMS server certificate. With Cosmian's `expose_nethsm`, it also terminates TLS for `nethsm.<domain_name>` and forwards to the NetHSM test instance, whose self-signed certificate it does not verify. Long-lived gRPC streams have their timeouts disabled.

On the `docker` backend Traefik discovers services from container labels through the Docker socket. Apple's `container` has no Docker socket, so on the `apple` backend the same labels arrive through `routes`, and Traefik reads them from its file provider.

## Usage

```hcl
module "traefik" {
  source = "git::https://github.com/labsonline/devbox.git//service/traefik?ref=main"

  domain_name     = "sandbox.example.com"
  certificate     = module.acme.certificate
  kms_ca          = module.certs.ca_bundle
  kms_network     = module.cosmian.network_name
  netbird_network = module.netbird.network_name
  netbird_address = module.netbird.trusted_proxy
  docker_gid      = "0" # Docker Desktop; on Linux: stat -c %g /var/run/docker.sock
}
```

On the Apple backend, set `container_backend = "apple"`, leave out `netbird_address` and `docker_gid`, and pass the Cosmian and NetBird `traefik_routes` outputs through `routes`:

```hcl
routes = merge(module.cosmian.traefik_routes, module.netbird.traefik_routes)
```

## Inputs

| Name                | Type          | Default       | Required | Description                                                                                                                                                          |
| ------------------- | ------------- | ------------- | -------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `docker_gid`        | `string`      | `null`        | No       | Numeric id of the group that owns the Docker socket on the host (stat -c %g /var/run/docker.sock).                                                                   |
| `image_tag`         | `string`      | see code      | No       | Tag of the traefik image, pinned to the index digest (tag@sha256:...). The default is v3.6.25.                                                                       |
| `domain_name`       | `string`      | -             | Yes      | Base domain. Routes are `kms.<domain_name>`, `vpn.<domain_name>` and, when exposed, `nethsm.<domain_name>`.                                                                                                 |
| `certificate`       | `object`      | -             | Yes      | Wildcard certificate and key, the `certificate` output of `pki/acme`. It must cover `kms.<domain_name>` and `vpn.<domain_name>`, and `nethsm.<domain_name>` when the NetHSM is exposed. Sensitive.                          |
| `kms_network`       | `string`      | -             | Yes      | Name of the network Cosmian is on (its network_name output).                                                                                                         |
| `kms_ca`            | `string`      | -             | Yes      | PEM of the CA that signed Cosmian's server certificate.                                                                                                              |
| `kms_server_name`   | `string`      | `"cosmian"`   | No       | A SAN of Cosmian's server certificate.                                                                                                                               |
| `netbird_network`   | `string`      | `null`        | No       | Name of the network NetBird is on (its network_name output). Null leaves NetBird out.                                                                                |
| `netbird_address`   | `string`      | `null`        | No       | Fixed address NetBird trusts as its reverse proxy. Docker only: Apple's container cannot set an address, and a value there only draws a warning.                     |
| `container_backend` | `string`      | `"docker"`    | No       | Container backend: docker (the Docker API) or apple (Apple's container CLI, macOS).                                                                                  |
| `routes`            | `map(object)` | `{}`          | No       | Services behind Traefik, for the apple backend (docker discovers them from labels).                                                                                  |
| `http_port`         | `number`      | `80`          | No       | Host port for HTTP. Below 1024 needs root on macOS.                                                                                                                  |
| `https_port`        | `number`      | `443`         | No       | Host port for HTTPS. Below 1024 needs root on macOS. HTTP requests are redirected to this port.                                                                      |
| `kms_auth_port`     | `number`      | `8443`        | No       | Host port, on loopback, for the authentication server admin API. Null publishes none.                                                                                |
| `bind_address`      | `string`      | `"127.0.0.1"` | No       | Host address that publishes the Cosmian KMS ports (9998 and 5696). Loopback by default, so only this machine reaches the KMS; set 0.0.0.0 to open it to the network. |
| `network_mode` | `string` | `"bridge"` | No | bridge, or host to share the Docker host's network (Docker only). In host mode `kms_network` is not joined. |
| `listen_addresses` | `list(string)` | `[]` | No | Host mode only: at most one IPv4 and one IPv6 address for HTTP and HTTPS. IPv6 gets the `web6` and `websecure6` entrypoints. |

## Outputs

| Name             | Description                                                                               |
| ---------------- | ----------------------------------------------------------------------------------------- |
| `container_name` | Name of the Traefik container.                                                            |
| `unsupported`    | Settings the chosen container backend ignores, such as restart and log rotation on apple. |

## Resources Created

- `terraform_data.checks`
- `module.image`
- `module.traefik`

## Notes

- `kms_ca` must be the CA that signed Cosmian's server certificate, which is the `ca_bundle` of [`pki/certs`](../../pki/certs/README.md). `kms_server_name` must be one of that certificate's SANs.
- Ports below 1024 need root on macOS. Set `http_port` and `https_port` to higher values for an unprivileged run. The module redirects HTTP to the `https_port` host port (`to=:<https_port>`, not the entrypoint name, which would resolve to the container's internal 443). `http_port` and `https_port` must differ and must not be 9998, 5696 or `kms_auth_port`, which Traefik publishes for the Cosmian entrypoints. NetBird and Cosmian build their public URLs without a port, so NetBird login and the Cosmian public URL work only with `https_port = 443`.
- `docker_gid` is a numeric group id, required on the Docker backend and ignored by the Apple backend, which mounts no socket. `netbird_address` is not applied there either, and setting it draws a warning. On Docker, set `netbird_network` and `netbird_address` together, or neither.
- On Docker, Traefik reads the Docker socket. A read-only mount still allows the whole Docker API, so a compromised Traefik controls the host's containers. The module always mounts the socket and has no option for a docker-socket-proxy.
- `bind_address` (default loopback) publishes the Cosmian ports 9998 and 5696. The HTTP and HTTPS ports publish on every interface, and `kms_auth_port` (default 8443) on loopback only. Set `kms_auth_port = null` on a host where Cosmian runs elsewhere. Containers on the networks Traefik joins, NetBird's included, can still reach all of these ports, the container's 8443 among them. TLS is limited to 1.2 and later for the terminated routes; passthrough routes keep the backend's own TLS.
- The certificate and its key are in the Terraform state on both backends: protect it. On Apple they are also baked into a derived image `tf-traefik:<hash>`, which the driver removes on destroy and when the files change.
- Apple's `container` has no restart policy or log rotation here, so Traefik stays down after a crash or reboot until it is started again. The `unsupported` output lists what was dropped.
- Apple routes come from the `routes` input and are rewritten into a file provider config. Only these labels are carried over: router `rule`, `entrypoints`, `service`, `tls` and `priority`, plus `tls.passthrough` on TCP routers; service `loadbalancer.server.port`, plus `.scheme` and `.serverstransport` on HTTP services. A service with `traefik.enable = "false"` is left out. Any other `traefik.*` label, such as `middlewares`, fails the plan, as does the same router or service id from two services. On Docker, `routes` is ignored and the plan warns.
