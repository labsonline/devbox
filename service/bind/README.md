# service/bind

**Module:** `service/bind`
**Source:** `git::https://github.com/labsonline/devbox.git//service/bind?ref=main`
**Requires:** Terraform >= 1.4; `docker` ~> 4.7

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

| Name                | Type                | Default             | Required | Description                                                                                                                                                                                                                                                                                                                                        |
| ------------------- | ------------------- | ------------------- | -------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `zone`              | `string`            | -                   | Yes      | Zone that BIND is authoritative for, such as `sandbox.example.com`.                                                                                                                                                                                                                                                                                |
| `ns_ipv4`           | `string`            | -                   | Yes      | IPv4 address of the name server, published as the zone's NS address.                                                                                                                                                                                                                                                                               |
| `ns_ipv6`           | `string`            | `""`                | No       | IPv6 address of the name server. Empty publishes no AAAA record.                                                                                                                                                                                                                                                                                   |
| `image_tag`         | `string`            | `"9.20-26.04_edge"` | No       | `ubuntu/bind9` image tag.                                                                                                                                                                                                                                                                                                                          |
| `tsig_grants`       | `map(list(string))` | see code            | No       | Record types each TSIG key may update, by key name. Defaults: `terraform` any, `externaldns` any, `certmanager` TXT.                                                                                                                                                                                                                               |
| `tsig_secrets`      | `map(string)`       | -                   | Yes      | Base64 TSIG secret by key name. Must contain every key in `tsig_grants`. Sensitive.                                                                                                                                                                                                                                                                |
| `rndc_secret`       | `string`            | -                   | Yes      | Base64 secret of the `rndc` control key. Sensitive.                                                                                                                                                                                                                                                                                                |
| `default_ttl`       | `number`            | `300`               | No       | Default TTL of the zone, in seconds.                                                                                                                                                                                                                                                                                                               |
| `static_ns`         | `map(list(string))` | `{}`                | No       | Subdomain of the zone => addresses of the DNS servers that answer for it.                                                                                                                                                                                                                                                                          |
| `network_mode`      | `string`            | `"host"`            | No       | host, or bridge (Docker Desktop).                                                                                                                                                                                                                                                                                                                  |
| `publish_port`      | `number`            | `53`                | No       | Host port that publishes DNS in bridge mode. Below 1024 needs root on macOS.                                                                                                                                                                                                                                                                       |
| `publish_address`   | `string`            | `"127.0.0.1"`       | No       | Host address that publishes port 53 in bridge mode.                                                                                                                                                                                                                                                                                                |
| `dnssec_hsm`        | `object`            | `null`              | No       | Opt-in DNSSEC signing with keys on a NetHSM, `null` for an unsigned zone. Builds an amd64 BIND image with the OpenSSL PKCS#11 provider. Fields: `nethsm` (`address`, `sha256_fingerprints`, `insecure`, operator and administrator credentials), `algorithm` (default `ecdsap256sha256`), `ksk_lifetime` and `zsk_lifetime`. Sensitive. Sensitive. |
| `hsm_ubuntu_tag`    | `string`            | `"26.04"`           | No       | Ubuntu release the pkcs11 provider is taken from; it must match the one image_tag is built on.                                                                                                                                                                                                                                                     |
| `container_backend` | `string`            | `"docker"`          | No       | Container backend: docker (the Docker API) or apple (Apple's container CLI, macOS).                                                                                                                                                                                                                                                                |

## Resources Created

- `module.bind_image`
- `module.bind_hsm_image`
- `module.setup_image`
- `module.zones_volume`
- `module.setup`
- `module.bind`

## Notes

- The module has no outputs. Point clients at the address you chose for `ns_ipv4`, and publish port 53 with `network_mode = "bridge"` where the Docker host has no host networking (Docker Desktop, Podman machine). The Apple backend always publishes port 53.
- The zone volume keeps its data with `prevent_destroy`. Changing the zone inputs does not rewrite an existing zone file, because dynamic updates have changed it; edit it through RFC 2136 or `rndc`.
- With `dnssec_hsm` set, read the DS record to publish at the parent from the zone with `dnssec-dsfromkey`; the module does not output it.
- Terraform, ExternalDNS and cert-manager use the TSIG secrets from `tsig_secrets`. Keep them in `TF_VAR_tsig_secrets`, as `.example.env` shows, and never in a tfvars file.
