# pki/certs

**Module:** `pki/certs`
**Source:** `git::https://github.com/labsonline/devbox.git//pki/certs?ref=main`
**Requires:** Terraform >= 1.4; `tls` ~> 4.0; `local` ~> 2.5

## Description

Builds the sandbox's internal PKI with the Terraform `tls` provider: a self-signed root CA, an intermediate CA signed by the root, and one leaf certificate per entry in `leaves`, signed by the intermediate. The CA chain is the trust anchor the other modules share. Cosmian KMS verifies client certificates against it, Traefik trusts it upstream, and machines receive it as a CA certificate. Use it when you need mTLS material for the infra services. For the public wildcard certificate that Traefik serves to browsers, use [`pki/acme`](../acme/README.md) instead.

Every key is RSA 4096. The root is valid for five years, the intermediate for two, and leaves for 361 days with renewal 30 days before expiry. The files are written to `output_dir`: `ca-bundle.pem` (intermediate followed by root), `<leaf>.pem` and `<leaf>-key.pem` (mode 0600).

## Usage

```hcl
module "certs" {
  source     = "git::https://github.com/labsonline/devbox.git//pki/certs?ref=main"
  output_dir = "${path.root}/../pki"

  name = "Sandbox"

  leaves = {
    cosmian = {
      common_name  = "kms.sandbox.example.com"
      usage        = "server"
      dns_names    = ["kms.sandbox.example.com", "cosmian", "localhost"]
      ip_addresses = ["127.0.0.1"]
    }

    cosmian_client = { common_name = "admin", usage = "client" }
    vault_client   = { common_name = "vault", usage = "client" }
  }
}
```

Leaf names may contain letters, digits, `_` and `-`. They must not be `ca`, `ca-bundle`, `intermediate`, `intermediate-full` or `root`, and must not end in `-key`, because they would collide with the written files.

## Inputs

| Name            | Type          | Default | Required | Description                                                                                                                       |
| --------------- | ------------- | ------- | -------- | --------------------------------------------------------------------------------------------------------------------------------- |
| `name`          | `string`      | -       | Yes      | Organization name, also used in the CA common names.                                                                              |
| `leaves`        | `map(object)` | -       | Yes      | Leaf certificates by name. Each takes `common_name`, `usage` (`server` or `client`), and optional `dns_names` and `ip_addresses`. |
| `output_dir`    | `string`      | -       | Yes      | Where PEM files are written. Keep it out of git.                                                                                  |
| `mldsa_enabled` | `bool`        | `false` | No       | Also issue an ML-DSA (post-quantum) chain with OpenSSL 3.5 through `uv run files/mldsa.py`, written to `<output_dir>/mldsa`.      |

## Outputs

| Name           | Description                                                                             |
| -------------- | --------------------------------------------------------------------------------------- |
| `ca_bundle`    | Intermediate and root CA certificates as one PEM string.                                |
| `certificates` | Map of leaf name to `cert` and `key` PEM strings. Sensitive.                            |
| `files`        | Paths of the written files: `ca`, `certs` and `keys` (the last two keyed by leaf name). |

## Resources Created

- `tls_private_key.this`
- `tls_self_signed_cert.root`
- `tls_cert_request.this`
- `tls_locally_signed_cert.intermediate`
- `tls_locally_signed_cert.leaf`
- `local_file.ca`
- `local_file.cert`
- `local_sensitive_file.key`
- `terraform_data.mldsa`

## Notes

- The private keys of the root, the intermediate and every leaf are in the Terraform state, and the intermediate key signs every leaf. Keep the state private, and keep `output_dir` out of git.
- `certificates` is sensitive. Pass `ca_bundle` and the leaf `cert` and `key` values straight into the modules that consume them, as the usage guide shows.
- Changing a leaf reissues only that leaf. Changing `name` changes the CA subject names, so the CA certificates are reissued and every leaf follows.
- To keep the issuing CA key out of Terraform state, create an issuing CA inside Cosmian KMS and sign it under this chain. The runbook describes the steps.
