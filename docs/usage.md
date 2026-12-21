# Usage

This repository is a set of Terraform modules. You do not run it directly: you write a small root module per stack that calls the modules, and apply that. The usage guides below show one root module per task, adapted from the roots this repository was built and tested with. For the order to apply them in, follow the [runbook](runbook.md).

## Guides

| Guide                            | Covers                                                                                 | Modules                                                                                |
| -------------------------------- | -------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------- |
| [Certificates](usage-certs.md)   | Internal CA and leaf certificates; the public wildcard certificate from ACME           | `pki/certs`, `pki/acme`                                                                |
| [Infrastructure](usage-infra.md) | The edge proxy and key manager, with or without the optional DNS, VPN and BGP services | `service/traefik`, `service/cosmian`, `service/bind`, `service/netbird`, `service/frr` |
| [Key management](usage-kms.md)   | Cosmian KMS: HSM backends, the NetHSM test instance, and creating keys with Terraform  | `service/cosmian`                                                                      |
| [Machine seed](usage-machine.md) | The install seed for an Ubuntu host: autoinstall or cloud-init, network, CA and SSH    | `machine`                                                                              |
| [Redfish](usage-redfish.md)      | Installing a host through its BMC: bare metal (iLO, OpenBMC) and virtual (sushy-tools) | `machine/redfish`                                                                      |
| [Clusters](usage-cluster.md)     | Kubernetes with kind (the default), Apple `container` and k0s                          | `cluster`                                                                              |

The per-module reference, with every input and output, is in each module's README: [`pki/certs`](../pki/certs/README.md), [`pki/acme`](../pki/acme/README.md), [`service/cosmian`](../service/cosmian/README.md), [`service/traefik`](../service/traefik/README.md), [`service/bind`](../service/bind/README.md), [`service/netbird`](../service/netbird/README.md), [`service/frr`](../service/frr/README.md), [`machine`](../machine/README.md), [`machine/redfish`](../machine/redfish/README.md), [`cluster`](../cluster/README.md) and [`container`](../container/README.md).

Three more guides cover host setup: [Apple container](apple-container.md), [Podman](podman.md) and [MAAS](maas.md).

## Conventions

### Layout of a root

Each stack is one directory with its own state. The guides use this layout, side by side with a checkout of this repository:

```text
sandbox/
├── infra/                # usage-certs.md, usage-infra.md, usage-kms.md
│   └── optional/         # BIND, NetBird, FRR
├── cluster/              # usage-cluster.md
├── machine/              # usage-machine.md, usage-redfish.md
├── ondemand/
│   ├── kms/              # keys created in the KMS
│   ├── ca/               # an issuing CA in the KMS, and certificates issued from it
│   ├── gpg/              # a GPG release signing key in the KMS
│   └── dns/              # records created in BIND
├── pki/                  # generated certificates and keys (never committed)
└── .env                  # copied from .example.env (never committed)
```

### Module sources

Call a module from Git with a pinned reference, or from a local checkout while you develop:

```hcl
module "certs" {
  source = "git::https://github.com/labsonline/devbox.git//pki/certs?ref=main"
  # source = "../../devbox/pki/certs"   # local checkout
}
```

Pin `ref` to a tag for anything you keep. The `container` modules and `scripts/` resolve relative to the module, so a Git source and a local path both work.

### Secrets

Secrets enter through `TF_VAR_*` environment variables, never through `.tfvars` files. Copy [`.example.env`](../.example.env) to `.env`, fill it in, and load it:

```bash
cp .example.env .env
source .env
```

Declare each variable in the root with `sensitive = true`. The Terraform state still holds the values and the private keys of the generated certificates, so keep the state private and out of git. Generated files go to `pki/`, which is git-ignored.

### Container backend

The service modules take `container_backend`: `docker` (the default) or `apple` (Apple's `container` CLI on macOS). Pass one variable to every module in the root to switch them together:

```hcl
variable "container_backend" {
  type    = string
  default = "docker"
}
```

The backends differ in a few ways, listed in the [container README](../container/README.md) and in [Apple container](apple-container.md).

### Providers and tools

| Tool                              | Needed for                                                                  |
| --------------------------------- | --------------------------------------------------------------------------- |
| Terraform 1.6 or later            | Every module                                                                |
| Docker, or Podman as its stand-in | The `docker` backend, `kind`; see [Podman](podman.md)                       |
| Apple `container` 1.7 or later    | The `apple` backend and cluster                                             |
| `uv`                              | `scripts/container-driver.py`, `machine/redfish`, the optional ML-DSA chain |
| `kubectl`                         | Working with a cluster                                                      |
| `k0sctl`                          | The k0s cluster                                                             |
| `openssl` 3.5 or later            | Only `mldsa_enabled` in `pki/certs`                                         |

## Validate before you apply

Run these in every root before the first apply:

```bash
terraform fmt -recursive -check
terraform init
terraform validate
terraform plan
```

Read the plan. Volumes that hold keys and data are protected with `prevent_destroy`, so a plan that wants to replace one stops with an error instead of deleting it.
