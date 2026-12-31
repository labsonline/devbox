# pki/certs

**Module:** `pki/certs`
**Source:** `git::https://github.com/labsonline/devbox.git//pki/certs?ref=main`
**Requires:** Terraform >= 1.5; `tls` >= 4.2.1, < 5.0; `local` ~> 2.5

## Description

Builds the sandbox's internal PKI with the Terraform `tls` provider: a self-signed root CA, an intermediate CA signed by the root, and one leaf certificate per entry in `leaves`, signed by the intermediate. The CA chain is the trust anchor the other modules share. Cosmian KMS verifies client certificates against it, Traefik trusts it upstream, and machines receive it as a CA certificate. The root can also sign the certificate requests of external CAs (`csrs`). Use it when you need mTLS material for the infra services. For the public wildcard certificate that Traefik serves to browsers, use [`pki/acme`](../acme/README.md) instead.

Every key is RSA 4096. The root is valid for five years, the intermediate for two, and leaves for 361 days with renewal 30 days before expiry. The files are written to `output_dir`: `ca-bundle.pem` (intermediate followed by root), `<leaf>.pem` (mode 0644) and `<leaf>-key.pem` (mode 0600).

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

Leaf names may contain letters, digits, `_` and `-`. They must not be `ca`, `ca-bundle`, `intermediate`, `intermediate-full` or `root`, and must not end in `-key`, because they would collide with the written files. The check ignores case, because the default macOS and Windows file systems do, so `CA` is rejected too, and two names that differ only by case are rejected. A `server` leaf needs a DNS name or an IP address, and an IPv6 address cannot carry a zone ID (`fe80::1%eth0`).

### Signing an external CA

`csrs` takes certificate requests from CAs whose keys live elsewhere. The root signs each one as a CA certificate, beside the intermediate. The module writes `<name>.pem` (the signed certificate) and `<name>-chain.pem` (the certificate followed by the root).

```hcl
module "certs" {
  # ...
  csrs = {
    issuing = {
      csr_pem = file("${path.root}/issuing.csr")
    }
  }
}
```

| Field                   | Default | Description                                                                        |
| ----------------------- | ------- | ---------------------------------------------------------------------------------- |
| `csr_pem`               | -       | PEM certificate request. Its subject becomes the certificate's subject.            |
| `validity_period_hours` | `17520` | Lifetime, at most 43800 (the life of the root).                                    |
| `early_renewal_hours`   | `8760`  | Reissued by the first apply within this window. Must be below the validity period. |
| `max_path_length`       | -       | CA certificates that may follow this one, `1` or more. Unset means no limit.       |

> [!WARNING]
> A signed CA has no path length limit by default, so it can issue further CAs under this root. Sign only CAs you trust that far. A leaf-only limit (`pathlen:0`) is not available: the `tls` provider drops `0` ([issue 827](https://github.com/hashicorp/terraform-provider-tls/issues/827)), so the module rejects it.

Names follow the rules for leaf names, and must also not end in `-chain`. A name, or the name plus `-chain`, must not be a leaf name.

### An intermediate CA under a shared root

Set `external_root` to make the module an intermediate CA: it creates no root, and writes `intermediate.csr` (and `mldsa/intermediate.csr`) for a root held elsewhere to sign. Only signing requests and certificates move between the two, never keys.

1. Apply the CA. It writes the requests and issues no leaf.
2. On the root, add the requests to `csrs` and `mldsa_csrs`, then apply. It writes `<name>-chain.pem` and `mldsa/<name>-chain.pem`.
3. Pass each chain back as `chain_pem` and `mldsa_chain_pem`, then apply the CA again. Leaves are issued on each chain that is signed.

```hcl
module "certs" {
  # ...
  external_root = {
    chain_pem       = fileexists("signed/rsa.pem") ? file("signed/rsa.pem") : null
    mldsa_chain_pem = fileexists("signed/mldsa.pem") ? file("signed/mldsa.pem") : null
  }
}
```

The root signs an intermediate for two years and signs it again in its last year, on its next apply. Copy the new chain to the CA when that happens: the CA warns, but cannot renew itself. Use a new `output_dir`; one that holds a root of its own is refused.

### An intermediate signed on the root's host

When the intermediate is on the same host as its root, it can be signed without moving requests around. Set `root_cert_pem` and `root_key_pem` from the root instance's outputs (for example through `terraform_remote_state`), and `root_mldsa_dir` to its `mldsa` directory. The module creates no root, signs the intermediate on apply, and writes `intermediate-key.pem` for `issuer_dir`. The root key then sits in both states, so use `external_root` when the two are on different hosts.

### Leaves in a separate state

Set `issuer_dir` to the `output_dir` of an intermediate CA made with `external_root`, on the same host. The module then creates no CA and only issues `leaves`, so adding a certificate never touches the CA's state. It reads `ca-bundle.pem` and `intermediate-key.pem` from that directory (and `mldsa/`), so apply the CA with its signed chains first. The intermediate key also ends up in this instance's state.

```hcl
module "certs" {
  # ...
  issuer_dir = "${path.root}/../pki/site"
  output_dir = "${path.root}/../pki/site"
}
```

## Inputs

| Name            | Type          | Default | Required | Description                                                                                                                                |
| --------------- | ------------- | ------- | -------- | ------------------------------------------------------------------------------------------------------------------------------------------ |
| `name`          | `string`      | -       | Yes      | Organization name, also used in the CA common names.                                                                                       |
| `leaves`        | `map(object)` | -       | Yes      | Leaf certificates by name. The name is the file name stem, so it is checked without regard to case.                                        |
| `csrs`          | `map(object)` | `{}`    | No       | External CA signing requests to sign with the root, by file name stem.                                                                     |
| `external_root` | `object`      | `null`  | No       | Makes this an intermediate CA under a root held elsewhere: `chain_pem` and `mldsa_chain_pem`.              |
| `issuer_dir`    | `string`      | `null`  | No       | Issue leaves only, under the intermediate CA in this directory.                                            |
| `root_cert_pem` | `string`      | `null`  | No       | Sign this intermediate here with another instance's root. Needs `root_key_pem`.                            |
| `root_key_pem`  | `string`      | `null`  | No       | Private key of that root. Sensitive.                                                                       |
| `root_mldsa_dir` | `string`     | `null`  | No       | That root's `mldsa` directory. Needed with `mldsa_enabled`.                                                |
| `mldsa_csrs`    | `map(string)` | `{}`    | No       | External ML-DSA CA signing requests to sign with the ML-DSA root, by file name stem.                       |
| `output_dir`    | `string`      | -       | Yes      | Where PEM files are written. Keep it out of git.                                                                                           |
| `mldsa_enabled` | `bool`        | `false` | No       | Also issue a post-quantum (ML-DSA) chain into <output_dir>/mldsa with the same leaves. Needs OpenSSL 3.5 or later and uv with Python 3.14. |

## Outputs

| Name           | Description                                                                             |
| -------------- | --------------------------------------------------------------------------------------- |
| `ca_bundle`    | Intermediate and root CA certificates as one PEM string.                                |
| `certificates` | Map of leaf name to `cert` and `key` PEM strings. Sensitive.                            |
| `csr_certificates` | Map of `csrs` name to `cert` and `chain` PEM strings.                              |
| `files`        | Paths of the written files: `ca`, `certs` and `keys` (by leaf), `csrs` and `csr_chains`. |
| `mldsa_files`  | Paths of the ML-DSA chain and leaves, or null when mldsa_enabled is false.              |

## Resources Created

- `tls_private_key.this`
- `tls_self_signed_cert.root`
- `tls_cert_request.this`
- `tls_locally_signed_cert.intermediate`
- `tls_locally_signed_cert.leaf`
- `tls_locally_signed_cert.csr`
- `local_file.ca`
- `local_file.cert`
- `local_sensitive_file.key`
- `local_file.csr_cert`
- `local_file.csr_chain`
- `terraform_data.mldsa`

## Notes

- `csrs` applies to the RSA chain only; use `mldsa_csrs` for the ML-DSA chain. ML-DSA signed CAs have `pathlen:0`.
- Version 4.2.1 of the `tls` provider is the minimum. An existing root that has an older version locked needs `terraform init -upgrade`.
- The private keys of the root, the intermediate and every leaf are in the Terraform state, and the intermediate key signs every leaf. Keep the state private, and keep `output_dir` out of git.
- `certificates` is sensitive. Pass `ca_bundle` and the leaf `cert` and `key` values straight into the modules that consume them, as the usage guide shows.
- Changing a leaf reissues only that leaf. Changing `name` changes the CA subject names, so the CA certificates are reissued and every leaf follows.
- To keep an issuing CA key out of Terraform state, create the issuing CA inside Cosmian KMS. The runbook describes the steps and what it has not verified.
- `output_dir` is created with mode 0700 because it holds the private keys. A directory that already exists keeps its mode, so tighten it yourself, and keep `output_dir` outside the repository: only `<output_dir>/mldsa` writes its own `.gitignore`, the RSA files do not. A renewal replaces a leaf key and certificate one after the other, so reload the services that read them after an apply instead of expecting an atomic pair.
- With `mldsa_enabled`, `uv run files/mldsa.py` writes a second chain to `<output_dir>/mldsa` with OpenSSL 3.5 or later (RSA keeps using the `tls` provider). It needs `uv` and Python 3.14, which `uv` downloads on the first run, so an offline first run fails. It only issues what is missing, changed or within 30 days of expiry, and the module re-runs it once a month (the month is a trigger, which is why `plantimestamp` needs Terraform 1.5). Reissue by hand with `terraform apply -replace='module.certs.terraform_data.mldsa[0]'`. Changing `name` makes the ML-DSA run stop with "NAME changed; delete ca.pem", because replacing the root means trusting it again everywhere; delete `<output_dir>/mldsa/ca.pem` when you mean it. `mldsa_files` lists the written paths. The ML-DSA certificates are mode 0644 and the keys 0600. The keys live only on disk, outside the Terraform state, and `terraform destroy` does not remove `<output_dir>/mldsa`: delete it yourself.

## Development

Run the tests of the ML-DSA script from `files/`. They skip themselves unless OpenSSL 3.5 or later is on the path:

```bash
cd files && uv run --python 3.14 python -m unittest
```
