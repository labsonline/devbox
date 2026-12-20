# SandBox

Sandboxed environment used to validate the infra side of a deployment flow
that will be packaged as a Kubernetes template leveraging
[k0rdent](https://k0rdent.github.io/docs/).

This repository is being rebuilt as a set of Terraform modules. The compose
files, rendered configuration and the per-service guides that used to live
here were removed in this layer, and each module (with its README and the usage
guides) lands in the layers above it. The README and `docs/` are rewritten in
the top layer of the stack.

## Features

- Terraform modules for the PKI, the infra services and the clusters, added
  one layer at a time.

## Prerequisites

- Terraform 1.4 or later (individual modules may require more).

## Installation

Nothing to install in this layer.

## Usage

See the module READMEs and `docs/` once the later layers land.

## Development

Formatting and lint configuration is added in the next layer.

## License

GPL-3.0, see [LICENSE](LICENSE).
