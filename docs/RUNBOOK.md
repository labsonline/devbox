# RunBook

This devbox validates the infra side of a deployment flow that will be
packaged as a Kubernetes template leveraging
[k0rdent](https://k0rdent.github.io/docs/). The repo is split in two:
**devbox** (this repo) covers everything up to and including cluster
creation — host provisioning, the infra services, and the k0s/kind
clusters — while the Kubernetes workloads (external-dns, cert-manager,
gateways, and the future k0rdent ServiceTemplate) live in the separate
`kubernetes` repo with a runbook of their own. This document only
sequences the other documents and adds the integration glue. Pick one
environment path:

- **Persistent** — VM provisioned with autoinstall
  ([AUTOINSTALL.md](AUTOINSTALL.md)), infra services under docker
  inside the VM, k0s installed from the cluster config
  ([CLUSTER.md](CLUSTER.md)).
- **Ephemeral** — podman host ([PODMAN.md](PODMAN.md)), FRR + BIND on
  the container host, kind + Cilium ([KIND.md](KIND.md)).

Each infra service is its own compose stack under `config/<service>/`,
configured from a per-stack env file copied from the committed
`*.example.env` (see the [README](../README.md#configuration-rendering)
for the template convention).

```mermaid
flowchart LR
  client[netbird client] -->|tcp 443| traefik[Traefik :80/:443]
  client -->|udp 3478 STUN| netbird
  le[Let's Encrypt] -->|udp+tcp 53| bind
  traefik -->|h2c / http| netbird[NetBird server + dashboard]
  traefik -->|https| cosmian[Cosmian KMS :9998]
  cilium[kind node / Cilium] -->|eBGP| frr[FRR, host net]
  workloads[cluster workloads] -->|RFC2136 TSIG| bind[BIND9, host net]
  frr -->|LB routes| kernel[host kernel]
  kernel --> cilium
```

## Table of contents

- [Address plan](#address-plan)
- [Environment](#environment)
- [Infra services](#infra-services)
- [Cluster](#cluster)
- [Workload handoff](#workload-handoff)
- [Trust the internal CA](#trust-the-internal-ca)
- [Teardown](#teardown)
- [Troubleshooting](#troubleshooting)

## Address plan

| What                       | IPv4                          | IPv6                    |
| -------------------------- | ----------------------------- | ----------------------- |
| sandbox VM (`oam`)         | `192.168.17.138`              | `fd00:192:168:17::138`  |
| kind network               | `10.20.0.0/16`                | `fd00:10:20::/64`       |
| kind bridge gateway (=FRR) | `10.20.0.1`                   | `fd00:10:20::1`         |
| LB pool (Cilium, kind)     | `172.30.255.0/24`             | `fd00:ff::/64`          |
| Pod subnet                 | `10.244.0.0/16`               | `fd00:10:244::/112`     |
| Service subnet (k0s)       | `10.96.0.0/12`                | `fd00:10:96::/108`      |
| `netbird` docker network   | `172.30.0.0/24` (traefik .10) | —                       |
| `cosmian` docker network   | `172.20.0.0/24` (traefik .10) | —                       |

Both clusters are IPv4-only as committed; the IPv6 column applies once
dual-stack is enabled. kind uses its own default service subnet. The
`kind` docker network itself has IPv6 as soon as you create it, which does
not make the cluster dual-stack.

ASNs: FRR `64513`, Cilium `64512`. Zone: `sandbox.testplay.io` — the
examples use it throughout, but it stays configurable via
`DOMAIN_NAME` in the environment, following the
`<environment>.<domain>` pattern. The zone must be publicly delegated
for Let's Encrypt — see [BIND](#bind) below.

## Environment

### Persistent — autoinstall + docker + k0s

1. (Optional) Provision the `kcm` cluster-manager host and the Redfish
   BMC emulator — [KCM.md](KCM.md).
2. Provision the sandbox VM with the autoinstall seed ISO —
   [AUTOINSTALL.md](AUTOINSTALL.md), then install Docker —
   [DOCKER.md](DOCKER.md).
3. Run the [infra services](#infra-services) inside the VM, then create
   the cluster — [CLUSTER.md](CLUSTER.md).

### Ephemeral — podman + kind

1. Prepare the host — [PODMAN.md](PODMAN.md): rootful podman machine,
   forwarding sysctls, and (macOS) the gvproxy forwards for `53/udp+tcp`.
2. Run [FRR](#frr) and [BIND](#bind) on the container host, then create
   the kind cluster with Cilium — [KIND.md](KIND.md).

For Let's Encrypt, both paths additionally need router port-forwards of
`53/udp+tcp` to the host (and `443` + `3478/udp` for NetBird on the
persistent path), plus a firewall allowance on macOS.

## Infra services

Deploy in this order — Traefik owns the docker networks the NetBird
and Cosmian stacks join as external; BIND and FRR are independent
host-network stacks.

Each stack ships a systemd unit (`config/<name>/cn.<name>.service`,
install steps in each service's page) whose `WorkingDirectory` expects
the stack at `/opt/devbox/<name>` on the host. The units encode the
ordering: `cn.netbird.service` and `cn.cosmian.service` require and
order after `cn.traefik.service`, so `systemctl enable --now` brings the
dependencies up in sequence.

### Traefik

Issue the wildcard certificate and start the shared ingress —
[TRAEFIK.md](TRAEFIK.md). Verify: `docker logs traefik` shows no router
conflicts, and both hostnames answer on 443.

### NetBird

Render `config.yaml`, then start the VPN stack —
[NETBIRD.md](NETBIRD.md). Browse `https://vpn.sandbox.testplay.io`,
create the admin user, and enroll a client with
`netbird up --management-url https://vpn.sandbox.testplay.io`.

### Cosmian KMS

Fill in `cosmian.env` and start the key manager —
[COSMIAN.md](COSMIAN.md). Verify `docker inspect cosmian` reports
healthy.

### BIND

Generate the TSIG secrets, render, and start —
[BIND.md](BIND.md#installation). Set `BIND_ZONE=sandbox.testplay.io`
and `BIND_NS_IPV4` to the **public** IP: it feeds the NS glue record,
and Let's Encrypt must reach it.

The seeded zone holds only the `ns` record. Before the first start,
uncomment the records you need in
[db.zone.tmpl](../config/bind/zones/db.zone.tmpl) (`vpn` for NetBird),
or add them later with `nsupdate`.

At the parent zone (registrar or your authoritative DNS for the parent
domain):

```text
sandbox.testplay.io.        NS    ns.sandbox.testplay.io.
ns.sandbox.testplay.io.     A     <PUBLIC IP>
```

Verify delegation end-to-end before wiring cert-manager:

```sh
dig +trace sandbox.testplay.io SOA          # must land on your BIND
dig @1.1.1.1 ns.sandbox.testplay.io A       # public resolution of the glue
```

The TSIG secrets appended to `config/bind/bind.env` are needed for the
Kubernetes Secrets in the workload repo — the contract is documented in
[BIND.md](BIND.md#integration).

### FRR

Render the config and start the BGP speaker —
[FRR.md](FRR.md#installation). Sessions establish once a cluster with BGP
enabled exists, which as committed means the [kind](KIND.md) cluster.
Expect one session per node in `show bgp summary`, and one host route per
LoadBalancer IP.

Test with a LoadBalancer (after the [cluster](#cluster) is up):

```sh
kubectl create deploy echo --image=ealen/echo-server:0.9.2 --port 80
kubectl expose deploy echo --type LoadBalancer --port 80
kubectl get svc echo   # expect an IP from the pool
curl http://<LB IP>/
```

## Cluster

- **Persistent**: render `cluster.yaml` and apply with k0sctl —
  [CLUSTER.md](CLUSTER.md). Cilium, OpenEBS, and Envoy Gateway install
  as part of cluster creation.
- **Ephemeral**: create the kind network, the cluster, and Cilium from
  the same OCI chart — [KIND.md](KIND.md).

## Workload handoff

Everything above the cluster — external-dns and cert-manager (wired to
BIND per [BIND.md](BIND.md#integration)), issuers, gateways, secrets
via [OpenBao](OPENBAO.md), and the future k0rdent ServiceTemplate — deploys from the
separate `kubernetes` repo; follow its runbook from here.

## Trust the internal CA

Import the sandbox Root CA (`pki/ca.pem`, generated per the
[README](../README.md#pki)) so TLS clients trust certificates issued by
the internal PKI. No VM imports it automatically.

**macOS** — adds to the System keychain and marks as trusted root:

```sh
sudo security add-trusted-cert -d -r trustRoot \
  -k /Library/Keychains/System.keychain pki/ca.pem
```

**Linux (Debian/Ubuntu)**:

```sh
sudo cp pki/ca.pem /usr/local/share/ca-certificates/sandbox-root-ca.crt
sudo update-ca-certificates
```

## Teardown

If this host still runs the former OpenBao compose stack, back up its
volumes first ([OPENBAO.md](OPENBAO.md#keep-the-data-of-an-existing-compose-stack)).

```sh
k0sctl reset -c config/cluster/cluster.yaml    # or: kind delete cluster
export DOMAIN_NAME=sandbox.testplay.io
docker compose --env-file config/netbird/netbird.env \
  -f config/netbird/compose.yml down -v    # -v wipes peers
docker compose --env-file config/cosmian/cosmian.env \
  -f config/cosmian/compose.yml down    # keep volumes = keep keys
docker compose --env-file config/traefik/traefik.env \
  -f config/traefik/compose.yml down
docker compose --env-file config/frr/frr.env -f config/frr/compose.yml down
docker compose --env-file config/bind/bind.env -f config/bind/compose.yml down
set -a; source config/bind/bind.env; set +a      # sets BIND_ZONE
rm -f "config/bind/zones/db.${BIND_ZONE:?}"*   # zone data + journal; keeps db.zone.tmpl
# remove parent-zone delegation if the zone won't return
```

> [!CAUTION]
> `down -v` on the NetBird stack deletes the `data` volume (all peers
> and their keys); removing the rendered zone files destroys every
> dynamic record BIND accepted; and removing the Cosmian volumes destroys
> the stored keys and the HSM token. All are unrecoverable.

## Troubleshooting

- **Traefik takes a site down after a deploy**: duplicate router or
  service names across stacks — names are daemon-global; check
  `docker logs traefik` ([TRAEFIK.md](TRAEFIK.md#adding-a-service)).
- **netbird container restarts, cannot bind :80**: the hardened cap set
  assumes the image runs as root; if upstream switches to a non-root
  user, move `server.listenAddress` to an unprivileged port and update
  the two `loadbalancer.server.port` labels.
- **BGP sessions Idle**: confirm the peering network has the expected
  subnet and existed before the cluster ([KIND.md](KIND.md#networks)), and
  that `cilium.bgpControlPlane.enabled` is `true`.
- **LoadBalancer IP not routed**: check the advertisement selector in the
  Cilium values ([KIND.md](KIND.md#cilium)).
- **LE validation fails, internal lookups work**: delegation — re-run
  `dig +trace sandbox.testplay.io SOA` from outside; check router 53
  forwards and, on macOS, the gvproxy expose (it does not survive
  `podman machine stop`; re-run the [PODMAN.md](PODMAN.md#macos)
  forwards after every VM restart).
