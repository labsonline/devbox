# RunBook

This sandbox validates the deployment flow that will be packaged as a
Kubernetes template leveraging [k0rdent](https://k0rdent.github.io/docs/).
This runbook only sequences the other documents and adds the integration
glue — verification, public DNS delegation, and the
external-dns/cert-manager wiring. Pick one environment path:

- **Persistent** — VM provisioned with autoinstall
  ([AUTOINSTALL.md](AUTOINSTALL.md)), k0s installed from the cluster
  config ([CLUSTER.md](CLUSTER.md)).
- **Ephemeral** — podman host ([PODMAN.md](PODMAN.md)), kind + Cilium
  ([KIND.md](KIND.md)).

In both, the infra services — [FRR](FRR.md), [BIND9](BIND.md), and
[wg-easy](WIREGUARD.md) — run from the root
[compose.yaml](../compose.yaml) profiles (`frr`, `dns`, `vpn`),
configured from a single `.env` at the repo root: on the container host
for the ephemeral path, or directly inside the VM for the persistent
path. Workloads are then deployed per [MANIFESTS.md](MANIFESTS.md) — the
part that will be converted to a k0rdent ServiceTemplate.

```text
wg client ──udp 51820──▶ Mac ──gvproxy──▶ wg-easy (wgnet bridge, NAT)
                                              │ host forwards via FRR routes
Let's Encrypt ──udp/tcp 53──▶ Mac ──gvproxy──▶ BIND (host net)
                                              ▲ RFC2136 (TSIG)
kind nodes (Cilium) ──eBGP v4+v6──▶ FRR (host net) ──▶ LB routes in VM kernel
```

```mermaid
flowchart LR
  client[wg client] -->|udp 51820| mac[Mac / gvproxy]
  le[Let's Encrypt] -->|udp+tcp 53| mac
  mac --> wg[wg-easy<br>wgnet bridge, NAT]
  mac --> bind[BIND9<br>host net]
  cilium[kind nodes<br>Cilium] -->|eBGP v4+v6| frr[FRR<br>host net]
  cilium -->|RFC2136 TSIG| bind
  frr -->|LB routes| kernel[VM kernel]
  wg -->|via FRR routes| kernel
  kernel --> cilium
```

## Table of contents

- [Address plan](#address-plan)
- [Environment](#environment)
- [Infra services](#infra-services)
- [Workloads](#workloads)
- [Teardown](#teardown)
- [Troubleshooting](#troubleshooting)

## Address plan

| What                  | IPv4              | IPv6                |
| --------------------- | ----------------- | ------------------- |
| kind network          | `10.20.0.0/16`    | `fd00:10:20::/64`   |
| kind bridge gateway   | `10.20.0.1`       | `fd00:10:20::1`     |
| LB pool (Cilium)      | `172.30.255.0/24` | `fd00:ff::0/112`     |
| wgnet bridge          | `10.90.0.0/24`    | `fd00:90::0/64`      |
| wgnet gateway (= DNS) | `10.90.0.1`       | `fd00:90::1`        |
| wg client tunnels     | `10.8.0.0/24`     | `fd42:42:42::0/64`   |
| Pod subnet            | `10.244.0.0/16`   | `fd00:10:244::0/112` |
| Service subnet        | `10.96.0.0/12`    | `fd00:10:96::0/108`  |

ASNs: FRR/host `64513`, Cilium `64512`. Zone: `__ZONE__` (substitute
everywhere; must be publicly delegated for Let's Encrypt — see
[BIND](#bind) below). The kind network values match the `FRR_*` defaults
in [example.env](../example.env) and the peer addresses in
[hack/sandbox/cilium-bgp.yaml](../hack/sandbox/cilium-bgp.yaml).

BIND has three faces — same daemon, different consumers:

| Consumer                  | Reaches BIND at          |
| ------------------------- | ------------------------ |
| Let's Encrypt (public)    | public IP (router → Mac) |
| external-dns/cert-manager | `10.20.0.1` (kind gw)    |
| wg clients (pushed DNS)   | `WG_DNS` from `.env`     |

## Environment

### Persistent — autoinstall + k0s

1. Provision the VM with the autoinstall seed ISO —
   [AUTOINSTALL.md](AUTOINSTALL.md).
2. Install k0s from the cluster config and export `KUBECONFIG` —
   [CLUSTER.md](CLUSTER.md).

The [infra services](#infra-services) then run directly inside the VM.

### Ephemeral — podman + kind

1. Prepare the host — [PODMAN.md](PODMAN.md): rootful podman machine,
   sysctls, kernel modules, and (macOS) the gvproxy forwards for
   `51820/udp` and `53/udp+tcp`.
2. Create the kind network, the cluster, and Cilium (BGP peering + LB
   pool) — [KIND.md](KIND.md).

For Let's Encrypt and road-warrior access, both paths additionally need
router port-forwards of `53/udp+tcp` and `51820/udp` to the host, and
(macOS) a firewall allowance.

## Infra services

All three are compose profiles configured from `.env`
(`cp example.env .env` once — the defaults already match the
[address plan](#address-plan)). Deploy in this order.

### FRR

Render the config and start the `frr` profile —
[FRR.md](FRR.md#installation). Verify per [FRR.md](FRR.md#usage): expect
sessions = nodes × 2 families in `show bgp summary`, and one host route
per LoadBalancer IP.

Test with a dual-stack LoadBalancer:

```sh
kubectl create deploy echo --image=ealen/echo-server:0.9.2 --port 80
kubectl expose deploy echo --type LoadBalancer --port 80 \
  --overrides '{"spec":{"ipFamilyPolicy":"PreferDualStack","ipFamilies":["IPv4","IPv6"]}}'
kubectl get svc echo   # expect one IP from each pool block
# from inside the VM (podman machine ssh):
curl http://<v4 LB IP>/ ; curl "http://[<v6 LB IP>]/"
```

### BIND

Generate the TSIG secrets, render, and start the `dns` profile —
[BIND.md](BIND.md#installation). Set `BIND_ZONE=__ZONE__` and
`BIND_NS_IPV4` to the **public** IP of the Mac/router: it feeds the NS
glue record, and Let's Encrypt must reach it.

At the parent zone (registrar or your authoritative DNS for the parent
domain):

```text
__ZONE__.        NS    ns1.__ZONE__.
ns1.__ZONE__.    A     <PUBLIC IP>
```

Verify delegation end-to-end before touching cert-manager:

```sh
dig +trace __ZONE__ SOA          # must land on your BIND
dig @1.1.1.1 ns1.__ZONE__ A      # public resolution of the glue
```

The TSIG secrets appended to `.env` are needed for the Kubernetes
Secrets below — extract them, then remove from `.env`.

### external-dns + cert-manager

Wire the cluster to BIND over RFC2136 (TSIG details in
[BIND.md](BIND.md#integration)):

```sh
kubectl create ns external-dns
kubectl -n external-dns create secret generic external-dns-tsig \
  --from-literal=tsig-secret='<BIND_TSIG_EXTERNAL_DNS_SECRET>'
sed 's/__ZONE__/your.zone.example/g' hack/sandbox/external-dns.yaml | kubectl apply -f -

helm repo add jetstack https://charts.jetstack.io
helm install cert-manager jetstack/cert-manager -n cert-manager \
  --create-namespace --set crds.enabled=true
kubectl -n cert-manager create secret generic cert-manager-tsig \
  --from-literal=tsig-secret-key='<BIND_TSIG_CERT_MANAGER_SECRET>'
kubectl apply -f hack/sandbox/cluster-issuer.yaml   # staging + prod
```

Annotate LB services for DNS: `external-dns.alpha.kubernetes.io/hostname:
echo.__ZONE__` → A + AAAA appear in BIND. Issue against
`letsencrypt-staging` first; switch to `-prod` once a Certificate goes
Ready. cert-manager writes `_acme-challenge` TXTs to `10.20.0.1:53`;
Let's Encrypt validates them via the public delegation.

```sh
dig @10.20.0.1 echo.__ZONE__ A +short
dig @10.20.0.1 echo.__ZONE__ AAAA +short
kubectl get certificate -A
```

### WireGuard

Start the `vpn` profile — [WIREGUARD.md](WIREGUARD.md#installation).
Clients are scoped by AllowedIPs to **LB pool + DNS only** (client-side
enforcement, per decision). DNS pushed to clients is `WG_DNS` from
`.env` — any address that reaches BIND from the VM works (the VM `eth0`
address or the wgnet gateway `10.90.0.1`), as long as it is included in
`WG_ALLOWED_IPS`.

The UI is published on the VM's loopback — from the Mac:
`podman machine ssh -L 51821:127.0.0.1:51821` then browse localhost.
Create a peer, scan QR, then from the client:

```sh
ping 172.30.255.1            # v4 LB
ping6 fd00:ff::1             # v6 LB (address per `kubectl get svc`)
dig echo.__ZONE__ AAAA       # resolves via pushed DNS (WG_DNS)
curl https://echo.__ZONE__/  # LE cert, dual-stack, end to end
```

Verify scope: routes on the client show only the LB pool blocks and the
pushed DNS address(es) via the tunnel — nothing else.

### Trust the internal CA (optional)

Once connected via WireGuard, import the sandbox Root CA so that
`curl`, browsers, and other TLS clients trust certs issued by the
internal PKI.

Fetch the root certificate using the `root` issuer alias:

```sh
vault read -namespace=sandbox -field=certificate pki/issuer/root > hack/ca.crt
```

**macOS** — adds to the System keychain and marks as trusted root:

```sh
sudo security add-trusted-cert -d -r trustRoot \
  -k /Library/Keychains/System.keychain hack/ca.crt
```

**Linux (Debian/Ubuntu)**:

```sh
sudo cp hack/ca.crt /usr/local/share/ca-certificates/sandbox-root-ca.crt
sudo update-ca-certificates
```

**Linux (RHEL/Fedora)**:

```sh
sudo cp hack/ca.crt /etc/pki/ca-trust/source/anchors/sandbox-root-ca.crt
sudo update-ca-trust
```

## Workloads

Deploy the actual workloads — namespaces, OpenBao/External Secrets
wiring, issuers, gateways, MinIO — per [MANIFESTS.md](MANIFESTS.md).

## Teardown

```sh
kind delete cluster                      # or: k0sctl reset (CLUSTER.md)
podman compose --profile vpn down -v     # -v wipes peers
podman compose --profile frr down
podman compose --profile dns down
rm -f "config/bind/zones/db.${BIND_ZONE}"*   # zone data + journal; keeps db.zone.tmpl
# remove parent-zone delegation if the zone won't return
```

> [!CAUTION]
> `down -v` deletes the `wg-data` volume (all peers and their keys), and
> removing the rendered zone files destroys every dynamic record BIND
> accepted. Both are unrecoverable.

## Troubleshooting

- **BGP sessions Idle**: `podman network inspect kind` — confirm dual
  subnets; Cilium peers dial `10.20.0.1`/`fd00:10:20::1`, which only
  exist if the network was created per [KIND.md](KIND.md#networks)
  *before* the cluster.
- **v6 session up, no v6 routes**: service missing
  `ipFamilies: [IPv4, IPv6]`, or pool's v6 block exhausted/absent.
- **wg client reaches v4 LB but not v6**: `wgnet` lost its v6 subnet
  (recreated manually?), or `ip6table_nat` not loaded in the VM.
- **wg traffic dies at the VM**: netavark inter-network forwarding —
  check `podman network inspect wgnet kind` (neither should set
  `isolate=true`) and that FRR routes exist (`ip route` in the VM).
- **LE validation fails, internal lookups work**: delegation — re-run
  `dig +trace __ZONE__ SOA` from outside; check router 53 forwards and
  the gvproxy expose (it does not survive `podman machine stop`; re-run
  the [PODMAN.md](PODMAN.md#macos) forwards after every VM restart).
- **TLS handshakes hang, small queries fine**: MTU — wg default 1420 is
  correct here; don't raise it across gvproxy.
