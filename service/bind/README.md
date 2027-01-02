# service/bind

**Module:** `service/bind`
**Source:** `git::https://github.com/labsonline/devbox.git//service/bind?ref=main`
**Requires:** Terraform >= 1.5; `docker` ~> 4.7

## Description

Runs [BIND 9](https://www.isc.org/bind/) as the authoritative primary for the sandbox zone. The zone file is seeded once into a named volume, then BIND owns it: dynamic updates arrive over RFC 2136, signed with TSIG keys, and `rndc` is available for control. Each TSIG key is limited to the record types in `tsig_grants`, so ExternalDNS, cert-manager and Terraform each get only what they need. Recursion is limited to local networks and forwards to public resolvers.

An optional DNSSEC mode keeps the zone's signing keys on a NetHSM through the OpenSSL PKCS#11 provider, so the private keys never touch a disk.

## Usage

```hcl
module "bind" {
  source = "git::https://github.com/labsonline/devbox.git//service/bind?ref=main"

  zone         = "sandbox.example.com"
  ns_ipv4      = "127.0.0.1"
  network_mode = "bridge" # Docker Desktop
  tsig_secrets = var.tsig_secrets
  rndc_secret  = var.rndc_secret

  # Delegate a subdomain to another name server:
  # static_ns = { maas = ["10.0.0.3", "fd00::3"] }
}
```

## Inputs

| Name                | Type                | Default       | Required | Description                                                                                                                                                                                                                                                                                                                             |
| ------------------- | ------------------- | ------------- | -------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `zone`              | `string`            | -             | Yes      | Zone that BIND is authoritative for, such as `sandbox.example.com`.                                                                                                                                                                                                                                                                     |
| `ns_ipv4`           | `string`            | -             | Yes      | IPv4 address of the name server, published as the zone's NS address.                                                                                                                                                                                                                                                                    |
| `ns_ipv6`           | `string`            | `""`          | No       | IPv6 address of the name server. Empty publishes no AAAA record.                                                                                                                                                                                                                                                                        |
| `image_tag`         | `string`            | see code      | No       | Tag of the ubuntu/bind9 image, pinned to the index digest (tag@sha256:...). The tag part names the derived HSM image.                                                                                                                                                                                                                   |
| `tsig_grants`       | `map(list(string))` | see code      | No       | Record types each TSIG key may update, by key name. Defaults: `terraform` any, `externaldns` any, `certmanager` TXT.                                                                                                                                                                                                                    |
| `tsig_secrets`      | `map(string)`       | -             | Yes      | Base64 TSIG secret by key name. Must contain every key in `tsig_grants`. Sensitive.                                                                                                                                                                                                                                                     |
| `rndc_secret`       | `string`            | -             | Yes      | Base64 secret of the `rndc` control key. Sensitive.                                                                                                                                                                                                                                                                                     |
| `default_ttl`       | `number`            | `300`         | No       | Default TTL of the zone file, in seconds.                                                                                                                                                                                                                                                                                               |
| `static_ns`         | `map(list(string))` | `{}`          | No       | Subdomain of the zone => addresses of the DNS servers that answer for it.                                                                                                                                                                                                                                                               |
| `network_mode`      | `string`            | `"host"`      | No       | host, or bridge (Docker Desktop).                                                                                                                                                                                                                                                                                                       |
| `publish_port`      | `number`            | `53`          | No       | Host port that publishes DNS in bridge mode, and always on the apple backend.                                                                                                                                                                                                                                                           |
| `publish_address`   | `string`            | `"127.0.0.1"` | No       | Host address that publishes publish_port in bridge mode, and always on the apple backend.                                                                                                                                                                                                                                               |
| `listen_addresses` | `list(string)` | `[]` | No | Addresses BIND answers on, besides loopback. Empty listens on every address. |
| `dnssec_hsm`        | `object`            | `null`        | No       | Opt-in DNSSEC signing with keys on a NetHSM, `null` for an unsigned zone. Builds an amd64 BIND image with the OpenSSL PKCS#11 provider. Fields: `nethsm` (`address`, `sha256_fingerprints`, `insecure`, operator and administrator credentials), `algorithm` (default `ecdsap256sha256`), `ksk_lifetime` and `zsk_lifetime`. Sensitive. |
| `hsm_ubuntu_tag`    | `string`            | `"26.04"`     | No       | Ubuntu release the pkcs11 provider is taken from; it must match the one image_tag is built on.                                                                                                                                                                                                                                          |
| `container_backend` | `string`            | `"docker"`    | No       | Container backend: docker (the Docker API) or apple (Apple's container CLI, macOS).                                                                                                                                                                                                                                                     |

## Resources Created

- `terraform_data.checks`
- `module.bind_image`
- `module.bind_hsm_image`
- `module.setup_image`
- `module.zones_volume`
- `module.setup`
- `module.bind`

## Notes

- The only output is `unsupported`. Point clients at the address you chose for `ns_ipv4`, and publish port 53 with `network_mode = "bridge"` where the Docker host has no host networking (Docker Desktop, Podman machine). The Apple backend publishes `publish_port` (53 by default) as well. On a Mac, something may already listen on port 53 on every address (mDNSResponder does on some, see `sudo lsof -nP -i :53`), which makes publishing 53 fail on any address: set `publish_port` to a free port such as `5300` and point clients at it.
- The zone volume keeps its data with `prevent_destroy`. Changing the zone inputs does not rewrite an existing zone file, because dynamic updates have changed it; edit it through RFC 2136 or `rndc`.
- With `dnssec_hsm` set, read the DS record to publish at the parent from the zone with `dnssec-dsfromkey`; the module does not output it.
- Terraform, ExternalDNS and cert-manager use the TSIG secrets from `tsig_secrets`. Keep them in `TF_VAR_tsig_secrets` (and `rndc_secret` in `TF_VAR_rndc_secret`), never in a tfvars file.
- In `host` mode (the default) the container runs as a non-root user with every capability dropped, so a Linux Docker host must allow unprivileged binds to port 53: `sysctl net.ipv4.ip_unprivileged_port_start=53` (or lower). `bridge` mode sets that sysctl inside the container. Without it named cannot open port 53.
- In `host` mode BIND listens on every interface of the host, answers queries from anyone and recurses for every directly attached subnet, so run it that way only on a trusted network; `publish_address` and `publish_port` do not apply there. Recursion is allowed for `localnets` and `localhost`, and zone transfers are denied except to the `externaldns` key. In `bridge` mode every published connection reaches BIND from the Docker gateway, which counts as local, so keep `publish_address` on loopback or a trusted interface: `0.0.0.0` makes an open recursive resolver.
- The plan fails unless `tsig_grants` and `tsig_secrets` name the same keys. `zone` must be a lower-case domain name.
- With `dnssec_hsm`, the Administrator passphrase is in the BIND container's environment, because BIND creates its keys on the NetHSM itself, and the operator passphrase is both in an environment variable and in `hsm.pin`. Anyone who can inspect the container or read its files sees them. Both key lifetimes default to `unlimited`, so keys do not roll over unless you set them. This DNSSEC path has not been run against a live NetHSM.
- Files with secrets (`named.conf.keys`, `rndc.key`, `hsm.pin`, `p11nethsm.conf`) are written 0400 for the BIND user on the `apple` backend (`rndc.key` 0440, so that the health check can read it). The Docker provider cannot set a mode or owner on an upload, so on `docker` they are root-owned and world-readable inside the container.
- Every secret passed to this module is kept in the Terraform state, and on the `apple` backend also in a local image layer: protect the state backend and the local image store.
- The health check is `rndc status`, so it proves that named runs, not that it serves: a zone that failed to load, a port 53 bind error or a signing failure still reports healthy. Query the server after the first apply.
- The `apple` backend has no restart policy and no `no-new-privileges` (see the `unsupported` output). If the container stops, `terraform plan` shows no change: run `terraform apply -replace='module.bind.module.bind.terraform_data.apple[0]'`.
- Before unsetting `dnssec_hsm` on a zone whose DS record is published, remove the DS record at the parent and wait for its TTL, or validating resolvers will reject the zone.
