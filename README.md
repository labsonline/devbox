# SandBox

Sandboxed environment used to validate the deployment flow that will be
packaged as a Kubernetes template leveraging
[k0rdent](https://k0rdent.github.io/docs/). It supports two paths — an
ephemeral kind cluster or a persistent k0s VM — with shared infra
services (FRR, BIND9, wg-easy) run as profiles of the root
[compose.yaml](compose.yaml), and the actual workloads (the future
k0rdent ServiceTemplate) deployed from [manifest/](manifest/). Start
with the [runbook](docs/RUNBOOK.md), which sequences everything.

## Documentation

| Document                              | Purpose                                                           |
| ------------------------------------- | ----------------------------------------------------------------- |
| [RUNBOOK.md](docs/RUNBOOK.md)         | End-to-end sequence: environment paths, infra services, workloads |
| [AUTOINSTALL.md](docs/AUTOINSTALL.md) | Persistent path step 1 — unattended Ubuntu VM via seed ISO        |
| [CLUSTER.md](docs/CLUSTER.md)         | Persistent path step 2 — k0s cluster via k0sctl                   |
| [PODMAN.md](docs/PODMAN.md)           | Ephemeral path step 1 — podman host preparation                   |
| [KIND.md](docs/KIND.md)               | Ephemeral path step 2 — kind network, cluster, and Cilium         |
| [FRR.md](docs/FRR.md)                 | Infra service — BGP speaker for LoadBalancer reachability         |
| [BIND.md](docs/BIND.md)               | Infra service — authoritative DNS with RFC2136/TSIG               |
| [WIREGUARD.md](docs/WIREGUARD.md)     | Infra service — wg-easy road-warrior access                       |
| [MANIFESTS.md](docs/MANIFESTS.md)     | Workload deployment — the future k0rdent ServiceTemplate          |

## PKI

Generate the CA chain (requires `yq`, `cfssl`, and `cfssljson`; inputs
in [cert.yaml](cert.yaml), outputs under [pki/](pki/)):

```sh
# Generate openssl config
yq '.config' cert.yaml -o json > pki/openssl.json

# Generate CA and Intermediate CA config
yq '.ca' cert.yaml -o json > pki/ca.json
yq '.intermediate' cert.yaml -o json > pki/intermediate.json

# Generate CA certificate and private key
cfssl genkey -config pki/openssl.json -initca pki/ca.json | cfssljson -bare pki/ca

# Generate Intermediate CA certificate and private key
cfssl gencert \
  -ca pki/ca.pem \
  -ca-key pki/ca-key.pem \
  -config pki/openssl.json \
  -profile intermediate \
  pki/intermediate.json | \
  cfssljson -bare pki/intermediate
```

---

**TODO:**

- [ ] Replace wg-easy with wg-portal
- [ ] Add TLS to wg-portal

---

## License

Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program. If not, see <https://www.gnu.org/licenses/>.
