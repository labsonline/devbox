# Certificates

Two modules issue certificates, for two different jobs. [`pki/certs`](../pki/certs/README.md) builds the sandbox's internal CA and the certificates the services use to talk to each other. [`pki/acme`](../pki/acme/README.md) obtains the public wildcard certificate that browsers trust.

| Need                                            | Module      | Trust                             |
| ----------------------------------------------- | ----------- | --------------------------------- |
| mTLS between services and clients, KMS identity | `pki/certs` | Your own CA, which you distribute |
| A certificate Traefik serves to browsers        | `pki/acme`  | A public CA such as Let's Encrypt |

## Internal CA and leaf certificates

`pki/certs` creates a root CA, an intermediate CA, and one leaf per entry in `leaves`. Put it in the infra root, because the Cosmian and Traefik modules consume its outputs.

```hcl
module "certs" {
  source     = "git::https://github.com/labsonline/devbox.git//pki/certs?ref=main"
  output_dir = "${path.root}/../pki"

  name = "Sandbox"

  leaves = {
    # The KMS server certificate. Its names must include the ones clients connect to.
    cosmian = {
      common_name  = "kms.sandbox.example.com"
      usage        = "server"
      dns_names    = ["kms.sandbox.example.com", "cosmian", "localhost"]
      ip_addresses = ["127.0.0.1"]
    }

    # The authentication server certificate.
    cosmian_auth = {
      common_name  = "cosmian-auth"
      usage        = "server"
      dns_names    = ["cosmian-auth", "localhost"]
      ip_addresses = ["127.0.0.1"]
    }

    # Client certificates. The common name is the user name the KMS sees.
    cosmian_client = { common_name = "admin", usage = "client" }
    vault_client   = { common_name = "vault", usage = "client" }
  }
}
```

The module writes PEM files to `output_dir`: `ca-bundle.pem` (the intermediate followed by the root), `<leaf>.pem` (mode 0644) and `<leaf>-key.pem` (mode 0600). It also returns them:

| Output         | Use                                                                     |
| -------------- | ----------------------------------------------------------------------- |
| `ca_bundle`    | The trust anchor. Pass it to Cosmian (`tls.ca`) and Traefik (`kms_ca`)  |
| `certificates` | Leaf `cert` and `key` strings, by leaf name. Sensitive                  |
| `files`        | Paths of the written files. Use them for `ckms` and Terraform providers |

Trust the CA on your workstation to open the services without warnings. The [runbook](runbook.md#trust-the-ca) has the macOS and Linux commands, a warning about what the trust covers, and the removal steps.

### Signing an external CA

To chain a CA whose key lives elsewhere to the sandbox root, pass its certificate request in `csrs`:

```hcl
csrs = {
  issuing = { csr_pem = file("${path.root}/issuing.csr") }
}
```

The module writes `issuing.pem` and `issuing-chain.pem` (the certificate followed by the root) to `output_dir`, and returns both in the `csr_certificates` output. The certificate is valid for two years and renews on the first apply in its last year. It has no path length limit, so it can also issue further CAs under the root: sign only a CA you trust that far. `max_path_length` sets a limit of `1` or more; the `tls` provider cannot write `0`. The [module README](../pki/certs/README.md#signing-an-external-ca) lists the fields.

### An intermediate CA for each host

To give a host its own CA under one root, set `external_root` on that host's module. It creates no root and writes `intermediate.csr` and `mldsa/intermediate.csr`. Pass those to the root's `csrs` and `mldsa_csrs`, then pass each signed chain back as `external_root.chain_pem` and `external_root.mldsa_chain_pem`. Only requests and certificates move between the two, never keys. The [module README](../pki/certs/README.md#an-intermediate-ca-under-a-shared-root) has the steps and how renewal works.

### Post-quantum chain

Set `mldsa_enabled = true` to also issue an ML-DSA chain with OpenSSL 3.5 or later, written to `<output_dir>/mldsa`. It is separate from the RSA chain.

### Rotation

Leaf certificates are valid for 361 days and renew 30 days before they expire, on the next apply. Changing one leaf reissues only that leaf. Changing `name` reissues the CAs, and every leaf with them, so redistribute the new `ca_bundle` afterwards.

> [!IMPORTANT]
> The CA and leaf private keys are in the Terraform state. For a CA key that must stay out of state, create an issuing CA in the KMS, as the [runbook](runbook.md#a-ca-held-in-the-kms) describes. That CA is standalone: whether the KMS can sign it under this chain is unverified, so clients that trust only this chain do not trust it yet.

## Public wildcard certificate

`pki/acme` asks an ACME CA for `<domain>` and `*.<domain>` with the DNS-01 challenge. Configure the ACME provider in the root, and pick the DNS backend that controls your zone.

### Cloudflare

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

  output_dir            = "${path.root}/../pki"
  dns_provider          = "cloudflare"
  domain_name           = "sandbox.example.com"
  email                 = "admin@example.com"
  cloudflare_api_token  = var.cloudflare_api_token
  recursive_nameservers = ["1.1.1.1:53"]
}
```

The token needs `Zone:Read` and `DNS:Edit` on the zone. Export it as `TF_VAR_cloudflare_api_token`.

### BIND over RFC 2136

When your own BIND server is authoritative for the zone, the module can use it instead:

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

`tsig_algorithm` defaults to `hmac-sha256` and must match the algorithm of the key in BIND. `pre_check_delay` waits before the CA checks the record, for a server that propagates slowly, and `recursive_nameservers` sets the resolvers that check it first. The TSIG key must be allowed to write TXT records: the default `terraform` grant allows any type. Let's Encrypt validates from the internet, so the zone has to be delegated to this server and port 53 reachable. For the staging directory, use `https://acme-staging-v02.api.letsencrypt.org/directory` as `server_url` while you test.

### Using the certificate

The `certificate` output holds the chain and the key. Pass it to Traefik:

```hcl
module "traefik" {
  # ...
  certificate = module.acme.certificate
}
```

The certificate renews on the apply that runs within `min_days_remaining` days (default 30) of its expiry; `not_after` shows the expiry. The `files` output lists what the module wrote under `output_dir`, which is created with mode 0700.
