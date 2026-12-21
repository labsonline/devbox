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
  # Test against the staging CA first: production rate limits are hard to wait out.
  # server_url = "https://acme-staging-v02.api.letsencrypt.org/directory"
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
  tsig_key_name = "certmanager" # TXT updates only
  tsig_secret   = var.tsig_secrets["certmanager"]
}
```

## Inputs

| Name                    | Type           | Default         | Required | Description                                                                                                    |
| ----------------------- | -------------- | --------------- | -------- | -------------------------------------------------------------------------------------------------------------- |
| `dns_provider`          | `string`       | `"cloudflare"`  | No       | DNS-01 backend: cloudflare or rfc2136.                                                                         |
| `domain_name`           | `string`       | -               | Yes      | Public zone, lower case with no wildcard and no trailing dot. The certificate covers it and *.<domain_name>.   |
| `email`                 | `string`       | -               | Yes      | ACME account contact.                                                                                          |
| `recursive_nameservers` | `list(string)` | `[]`            | No       | Resolvers for the propagation check, as host:port.                                                             |
| `pre_check_delay`       | `number`       | `0`             | No       | Seconds to wait after each DNS challenge record before the CA is asked to validate, for slow propagation.      |
| `min_days_remaining`    | `number`       | `30`            | No       | Renew when fewer days than this remain before expiry.                                                          |
| `output_dir`            | `string`       | `null`          | No       | Where to write the certificate and key (mode 0600 for the key, directories 0700). Null writes nothing.         |
| `cloudflare_api_token`  | `string`       | `null`          | No       | Cloudflare API token with Zone:Read and DNS:Edit on the zone. Required for dns_provider cloudflare. Sensitive. |
| `dns_server`            | `string`       | `null`          | No       | DNS server that accepts the RFC2136 update, as host:port. Required for dns_provider rfc2136.                   |
| `tsig_key_name`         | `string`       | `"certmanager"` | No       | Name of the TSIG key BIND grants the update to.                                                                |
| `tsig_secret`           | `string`       | `null`          | No       | Base64 secret of that TSIG key. Required for dns_provider rfc2136. Sensitive.                                  |
| `tsig_algorithm`        | `string`       | `"hmac-sha256"` | No       | TSIG algorithm of the key, as BIND names it. tsig-keygen makes hmac-sha256 keys unless asked otherwise.        |

## Outputs

| Name          | Description                                                                                                      |
| ------------- | ---------------------------------------------------------------------------------------------------------------- |
| `certificate` | Full chain (cert) and private key (key) in PEM, as the Traefik module's certificate input takes them. Sensitive. |
| `files`       | Paths of the certificate and key files written to output_dir, or an empty map.                                   |
| `not_after`   | Expiry time of the certificate.                                                                                  |

## Resources Created

- `tls_private_key.account`
- `acme_registration.this`
- `acme_certificate.wildcard`
- `local_file.fullchain`
- `local_sensitive_file.key`

## Notes

- A precondition fails the plan when the chosen backend lacks its credentials: `cloudflare` needs `cloudflare_api_token`, `rfc2136` needs `dns_server` and `tsig_secret`.
- Let's Encrypt validates from the public internet, so with `rfc2136` the zone must be delegated to your BIND server and port 53 (UDP and TCP) must be reachable.
- The certificate key, the ACME account key and the DNS credentials (`cloudflare_api_token` or `tsig_secret`) are in the Terraform state: protect the state backend. `output_dir` receives `<domain_name>.crt` (mode 0644) and `<domain_name>.key` (mode 0600); keep it out of git.
- The `certificate` output feeds the `certificate` input of the Traefik module.
- Empty or blank credentials fail the plan, before the CA is contacted. `dns_server` and `recursive_nameservers` must be `host:port`, and `domain_name` a lower-case name with no wildcard or trailing dot.
- `tsig_algorithm` (default `hmac-sha256`) must match the algorithm of the BIND key. For BIND, `tsig_key_name` is a key of the bind module's `tsig_grants`, and the TXT-only `certmanager` key is enough for ACME.
- Renewal happens only when `terraform apply` runs while fewer than `min_days_remaining` (default 30) days are left: nothing renews in the background, so apply at least that often, for example from a scheduled job.
- With split-horizon DNS the propagation check can time out with a vague error. Set `recursive_nameservers` to public resolvers, and raise `pre_check_delay` when records are slow to appear.
- `output_dir` is created with mode 0700, and the `files` output lists what was written there.
