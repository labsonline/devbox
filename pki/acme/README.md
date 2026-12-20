# pki/acme

**Module:** `pki/acme`
**Source:** `git::https://github.com/labsonline/devbox.git//pki/acme?ref=main`
**Requires:** Terraform >= 1.4; `tls` ~> 4.0; `local` ~> 2.5; `acme` ~> 2.48

## Description

Obtains a publicly trusted wildcard certificate (`<domain_name>` and `*.<domain_name>`) from an ACME CA with the DNS-01 challenge. It registers an ECDSA P-256 account, requests a P-256 certificate, renews it when fewer than 30 days remain, and optionally writes the full chain and key to `output_dir`. Use it to give Traefik a certificate that browsers trust. For internal mTLS certificates, use [`pki/certs`](../certs/README.md).

Two DNS backends are supported. `cloudflare` needs an API token with `Zone:Read` and `DNS:Edit` on the zone. `rfc2136` sends a TSIG-signed dynamic update to the DNS server you point it at, which is how the BIND module is driven.

The module does not configure the ACME provider. Declare it in the root module with the directory URL you want, as the usage example shows.

## Usage

```hcl
terraform {
  required_providers {
    acme = { source = "vancluever/acme", version = "~> 2.48" }
  }
}

provider "acme" {
  server_url = "https://acme-v02.api.letsencrypt.org/directory"
}

module "acme" {
  source = "git::https://github.com/labsonline/devbox.git//pki/acme?ref=main"

  output_dir            = "${path.root}/pki"
  dns_provider          = "cloudflare"
  domain_name           = "sandbox.example.com"
  email                 = "admin@example.com"
  cloudflare_api_token  = var.cloudflare_api_token
  recursive_nameservers = ["1.1.1.1:53"]
}
```

To validate against your own BIND server instead, switch the backend:

```hcl
module "acme" {
  source = "git::https://github.com/labsonline/devbox.git//pki/acme?ref=main"

  dns_provider  = "rfc2136"
  domain_name   = "sandbox.example.com"
  email         = "admin@example.com"
  dns_server    = "127.0.0.1:53"
  tsig_key_name = "terraform"
  tsig_secret   = var.tsig_secrets["terraform"]
}
```

## Inputs

| Name                    | Type           | Default        | Required | Description                                                                    |
| ----------------------- | -------------- | -------------- | -------- | ------------------------------------------------------------------------------ |
| `dns_provider`          | `string`       | `"cloudflare"` | No       | DNS-01 backend: cloudflare or rfc2136.                                         |
| `domain_name`           | `string`       | -              | Yes      | Public zone. The certificate covers it and *.<domain_name>.                    |
| `email`                 | `string`       | -              | Yes      | ACME account contact.                                                          |
| `recursive_nameservers` | `list(string)` | `[]`           | No       | Resolvers for the propagation check. Empty uses the system's.                  |
| `output_dir`            | `string`       | `null`         | No       | Where to write the certificate and key. Null writes nothing.                   |
| `cloudflare_api_token`  | `string`       | `null`         | No       | Token with Zone:Read and DNS:Edit on the zone. Sensitive.                      |
| `dns_server`            | `string`       | `null`         | No       | DNS server that accepts the RFC2136 update, as host:port.                      |
| `tsig_key_name`         | `string`       | `"acme"`       | No       | TSIG key name for the rfc2136 backend.                                         |
| `tsig_secret`           | `string`       | `null`         | No       | Base64 TSIG secret for the rfc2136 backend (algorithm hmac-sha256). Sensitive. |

## Outputs

| Name          | Description                                                                       |
| ------------- | --------------------------------------------------------------------------------- |
| `certificate` | Map with `cert` (certificate plus issuer chain) and `key` PEM strings. Sensitive. |
| `not_after`   | Expiry time of the current certificate.                                           |

## Resources Created

- `tls_private_key.account`
- `acme_registration.this`
- `acme_certificate.wildcard`
- `local_file.fullchain`
- `local_sensitive_file.key`

## Notes

- A precondition fails the plan when the chosen backend lacks its credentials: `cloudflare` needs `cloudflare_api_token`, `rfc2136` needs `dns_server` and `tsig_secret`.
- Let's Encrypt validates from the public internet, so with `rfc2136` the zone must be delegated to your BIND server and port 53 (UDP and TCP) must be reachable.
- The certificate key and the ACME account key are in the Terraform state. `output_dir` receives `<domain_name>.crt` (mode 0644) and `<domain_name>.key` (mode 0600); keep it out of git.
- The `certificate` output feeds the `certificate` input of the [Traefik module](../../service/traefik/README.md).
