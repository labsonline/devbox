# Devbox

Terraform modules for a sandbox that validates the infrastructure side of a deployment flow: internal and public certificates, a key manager, DNS, a VPN, BGP, host provisioning through Redfish, and a Kubernetes cluster. The flow is meant to be packaged as a Kubernetes template with [k0rdent](https://k0rdent.github.io/docs/). This repository covers everything up to and including cluster creation; the workloads that run on the cluster, and the k0rdent `ServiceTemplate`, live in the separate [`kubebox`](https://github.com/labsonline/kubebox) repository.

## Features

- A two-level internal PKI and an ACME wildcard certificate (Cloudflare or RFC 2136), in [`pki/`](pki/certs/README.md).
- Cosmian KMS with SoftHSM2 or a NetHSM behind it, Traefik as the edge, BIND for DNS, NetBird for the VPN and FRR for BGP, in [`service/`](service/cosmian/README.md).
- Every service runs on the Docker API or on Apple's `container` CLI, selected by `container_backend`, through the shared [`container/`](container/README.md) modules.
- An Ubuntu install seed ([`machine`](machine/README.md)) and a Redfish installer ([`machine/redfish`](machine/redfish/README.md)) for bare metal and sushy-tools VMs.
- A Kubernetes cluster ([`cluster`](cluster/README.md)) with kind (the default), Apple `container cluster` or k0s, with Cilium, BGP, OpenEBS and Envoy Gateway on k0s.

## Prerequisites

- Terraform 1.6 or later.
- A container engine for the services and the kind cluster: Docker, [Podman](docs/podman.md) as its stand-in, or Apple `container` 1.7 or later on macOS ([Apple container](docs/apple-container.md)).
- `uv`, for the container driver and the Redfish helper.
- `kubectl`, and `k0sctl` for the k0s cluster.
- A DNS zone you control, and a Cloudflare token or your own BIND server for the public certificate.

## Installation

Clone the repository and call its modules from your own root modules, either by path or from Git:

```bash
git clone https://github.com/labsonline/devbox.git
```

```hcl
module "certs" {
  source = "git::https://github.com/labsonline/devbox.git//pki/certs?ref=main"
  # ...
}
```

Pin `ref` to a tag for anything you keep. Copy [`.example.env`](.example.env) to `.env`, fill it in, and load it with `source .env`. `.env` is git-ignored: never commit secrets.

## Usage

Start with the [runbook](docs/runbook.md), which takes you from nothing to a running sandbox, and use the usage guides for the detail:

| Guide                                      | Covers                                                      |
| ------------------------------------------ | ----------------------------------------------------------- |
| [Runbook](docs/runbook.md)                 | The end-to-end sequence, the address plan, on-demand tasks  |
| [Usage](docs/usage.md)                     | Conventions and an index of the guides below                |
| [Certificates](docs/usage-certs.md)        | Internal CA, leaves and the ACME wildcard                   |
| [Infrastructure](docs/usage-infra.md)      | Traefik and Cosmian, with or without BIND, NetBird and FRR  |
| [Key management](docs/usage-kms.md)        | HSM backends, the NetHSM test instance, keys with Terraform |
| [Machine seed](docs/usage-machine.md)      | The Ubuntu install seed                                     |
| [Redfish](docs/usage-redfish.md)           | Installing hosts through the BMC, metal and sushy-tools     |
| [Clusters](docs/usage-cluster.md)          | kind, Apple and k0s                                         |
| [Apple container](docs/apple-container.md) | Running the sandbox on macOS without Docker                 |
| [Podman](docs/podman.md)                   | Podman as the Docker-compatible engine                      |
| [MAAS](docs/maas.md)                       | MAAS as an alternative way to provision machines            |

### Modules

| Module                                         | Purpose                                                        |
| ---------------------------------------------- | -------------------------------------------------------------- |
| [`pki/certs`](pki/certs/README.md)             | Root, intermediate and leaf certificates                       |
| [`pki/acme`](pki/acme/README.md)               | Public wildcard certificate with DNS-01                        |
| [`service/cosmian`](service/cosmian/README.md) | Cosmian KMS, its authentication server, a NetHSM test instance |
| [`service/traefik`](service/traefik/README.md) | Edge proxy and TLS                                             |
| [`service/bind`](service/bind/README.md)       | Authoritative DNS with RFC 2136 updates                        |
| [`service/netbird`](service/netbird/README.md) | Self-hosted NetBird management and dashboard                   |
| [`service/frr`](service/frr/README.md)         | BGP router                                                     |
| [`container`](container/README.md)             | Image, network, volume and run wrappers for both backends      |
| [`machine`](machine/README.md)                 | Ubuntu install seed                                            |
| [`machine/redfish`](machine/redfish/README.md) | Install through a Redfish BMC                                  |
| [`cluster`](cluster/README.md)                 | kind, Apple or k0s cluster                                     |

## Development

Validate every module before you commit:

```bash
terraform fmt -recursive -check
terraform -chdir=<module> init -backend=false
terraform -chdir=<module> validate
```

Run the unit tests of the container driver, and the checks the repository enforces:

```bash
uv run python -m unittest discover -s scripts
trunk check
```

Commits follow the conventional commit format and are signed. Lock files (`.terraform.lock.hcl`) are not committed. The module READMEs list each module's inputs and outputs; update them when an interface changes.

## License

GPL-3.0. See [LICENSE](LICENSE).
