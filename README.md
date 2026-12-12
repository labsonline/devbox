# SandBox

Sandboxed environment used to validate the infra side of a deployment
flow that will be packaged as a Kubernetes template leveraging
[k0rdent](https://k0rdent.github.io/docs/). This repo covers everything
up to and including cluster creation — host/VM provisioning, the docker
infra services (Traefik, NetBird, Cosmian KMS, BIND9, FRR), and the
clusters themselves — via two paths: an ephemeral kind cluster or a
persistent k0s VM. The Kubernetes workloads (the future k0rdent
ServiceTemplate) live in the separate `kubernetes` repo. Start with the
[runbook](docs/RUNBOOK.md), which sequences everything.

## Documentation

| Document                              | Purpose                                                     |
| ------------------------------------- | ----------------------------------------------------------- |
| [RUNBOOK.md](docs/RUNBOOK.md)         | End-to-end sequence: environment paths and infra services   |
| [KCM.md](docs/KCM.md)                 | kcm cluster-manager host and the Redfish BMC emulator       |
| [REDFISH.md](docs/REDFISH.md)         | Redfish API walkthrough — media mount, boot override, power |
| [MAAS.md](docs/MAAS.md)               | MAAS install/init — alternate machine-provisioning path     |
| [AUTOINSTALL.md](docs/AUTOINSTALL.md) | Persistent path step 1 — unattended Ubuntu VM via seed ISO  |
| [DOCKER.md](docs/DOCKER.md)           | Persistent path — docker engine on the VM (manual install)  |
| [CLUSTER.md](docs/CLUSTER.md)         | Persistent path step 2 — k0s cluster via k0sctl             |
| [PODMAN.md](docs/PODMAN.md)           | Ephemeral path step 1 — podman host preparation             |
| [KIND.md](docs/KIND.md)               | Ephemeral path step 2 — kind network, cluster, and Cilium   |
| [CONTAINER.md](docs/CONTAINER.md)     | Ephemeral cluster on macOS with Apple `container`           |
| [TRAEFIK.md](docs/TRAEFIK.md)         | Infra service — shared TLS ingress for the docker stacks    |
| [NETBIRD.md](docs/NETBIRD.md)         | Infra service — NetBird VPN for road-warrior access         |
| [COSMIAN.md](docs/COSMIAN.md)         | Infra service — Cosmian KMS with a SoftHSM2 or NetHSM HSM   |
| [OPENBAO.md](docs/OPENBAO.md)         | Reference — OpenBao server and vault configuration          |
| [BIND.md](docs/BIND.md)               | Infra service — authoritative DNS with RFC2136/TSIG         |
| [FRR.md](docs/FRR.md)                 | Infra service — BGP speaker for LoadBalancer reachability   |

## Configuration rendering

Every config that carries secrets or host-specific values is rendered
on the host from a committed template into a gitignored file, with
values from a per-stack env file (copy the committed `*.example.env`
and fill in the blanks). Two renderers are in use:

- **envsubst**, scoped to an explicit variable list where the target
  contains `$`-sequences of its own (password hashes, TSIG keys) —
  bind, frr, netbird, and the kcm host configs
- **yq**, which substitutes `${VAR}` in every string scalar of a YAML
  document — `config/cidata/user-data` and
  `config/cluster/cluster.yaml`

Traefik and Cosmian KMS need no rendering: compose reads their env files
directly. Most env files refer to `DOMAIN_NAME`, so export it before
sourcing them. The exact commands are in the matching document.

## PKI

Generate the CA chain (requires `yq`, `cfssl`, and `cfssljson`; inputs
in [config/cert.yaml](config/cert.yaml), outputs under [pki/](pki/)):

```sh
# Generate openssl config
yq '.config' config/cert.yaml -o json > pki/openssl.json

# Generate CA and Intermediate CA config
yq '.ca' config/cert.yaml -o json > pki/ca.json
yq '.intermediate' config/cert.yaml -o json > pki/intermediate.json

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

# Generate fullchain CA certificate
cp pki/intermediate.pem pki/intermediate-full.pem
cat pki/ca.pem >>pki/intermediate-full.pem
```

Leaf certificates (e.g. the `redfish` entry in
[config/cert.yaml](config/cert.yaml)) are issued from the intermediate.

---

## Todo

- [ ] add postgres
- [ ] add crowdsec
- [ ] configure vault with postgres
- [ ] configure netbird with postgres
- [ ] configure netbird with crowdsec
- [ ] configure netbird with reverse-proxy (netbird Helm chart)
- [ ] transition from docker compose to kubernetes with flux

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
