# Kind

Ephemeral dual-stack single-node kind cluster — the disposable
counterpart to the k0s cluster in [CLUSTER.md](CLUSTER.md). The cluster
config ([config/kind.example.yaml](../config/kind.example.yaml)) disables the default
CNI and kube-proxy: Cilium provides both, plus the BGP control plane
that peers with [FRR](FRR.md). Commands below use docker; on podman,
substitute `podman network create` and prefix `kind create cluster`
with `KIND_EXPERIMENTAL_PROVIDER=podman` (host preparation in
[PODMAN.md](PODMAN.md)). See [RUNBOOK.md](RUNBOOK.md) for the full
environment sequence.

## Networks

Create the network before the cluster — kind reuses an existing network
named `kind` instead of creating its own, which is how the bridge gets
predictable dual-stack subnets for BGP peering.

```sh
# Dual-stack kind network (kind reuses an existing "kind" network)
docker network create kind --ipv6 \
  --subnet 10.20.0.0/16 --gateway 10.20.0.1 \
  --subnet fd00:10:20::/64 --gateway fd00:10:20::1
```

These subnets are the single source of truth for BGP peering: they
match the `FRR_*` defaults in
[config/frr/frr.example.env](../config/frr/frr.example.env)
(`10.20.0.0/16`, router-id `10.20.0.1`), the peer addresses in the
Cilium values [below](#cilium) (`10.20.0.1` / `fd00:10:20::1`), and the
[RUNBOOK.md](RUNBOOK.md#address-plan) address plan. If you change them,
change all three together.

## Cluster

Copy the committed example to the gitignored `config/kind.yaml` and
adjust it if needed:

```sh
cp config/kind.example.yaml config/kind.yaml
kind create cluster --config config/kind.yaml
```

The node stays `NotReady` until Cilium is installed — expected with
`disableDefaultCNI: true`.

### Lifting values from cluster.yaml

[config/kind.example.yaml](../config/kind.example.yaml) is not tuned by hand — its
values are lifted from the persistent k0s cluster's
[config/cluster/cluster.yaml.tmpl](../config/cluster/cluster.yaml.tmpl)
(`spec.k0s.config.spec`) so the ephemeral cluster mirrors what runs in
the VM. When the cluster template changes, lift the new values across:

| cluster.yaml                                | kind / Cilium counterpart            |
| ------------------------------------------- | ------------------------------------ |
| `network.podCIDR` + `dualStack.IPv6podCIDR` | `networking.podSubnet`               |
| `network.serviceCIDR` + `IPv6serviceCIDR`   | `networking.serviceSubnet`           |
| `network.dualStack.enabled`                 | `networking.ipFamily: dual`          |
| `network.kubeProxy.disabled: true`          | `networking.kubeProxyMode: none`     |
| `featureGates`                              | `featureGates`                       |
| cilium chart `values` block                 | the helm values [below](#cilium)     |
| cilium `k8sServiceHost` (node address)      | node IPv4 at install time, see below |

### Node addresses

The node's IPv4 and IPv6 come from its `.status.addresses` — used,
among other things, as Cilium's `k8sServiceHost`:

```sh
NODE_IPV4=$(kubectl get nodes -o custom-columns='NAME:.metadata.name,ADDRESSES:.status.addresses[*].address' --no-headers | awk '{ print $2 }' | cut -d ',' -f 1)
NODE_IPV6=$(kubectl get nodes -o custom-columns='NAME:.metadata.name,ADDRESSES:.status.addresses[*].address' --no-headers | awk '{ print $2 }' | cut -d ',' -f 2)
```

On the [network above](#networks) these resolve to `10.20.0.2` and
`fd00:10:20::2`.

## Cilium

Cilium replaces the disabled CNI and kube-proxy, and its BGP control
plane advertises LoadBalancer IPs to FRR. It installs from the same OCI
chart the k0s cluster uses
(`oci://ghcr.io/labsonline/charts/cni`, which also creates the BGP peer
and LB pool resources), with values lifted from the cluster template —
only the peer addresses and nodePort range differ on the kind network:

```sh
kubectl label node kind-control-plane advertise=bgp
helm upgrade --install cilium oci://ghcr.io/labsonline/charts/cni \
  --namespace kube-system --version 1.0.7 -f - <<EOF
cilium:
  enabled: true
  kubeProxyReplacement: true
  k8sServiceHost: ${NODE_IPV4}
  k8sServicePort: 6443
  ipv6:
    enabled: true
  operator:
    replicas: 1
  nodePort:
    addresses:
      - 10.20.0.0/16
      - fd00:10:20::/64
  bgp:
    enabled: true
    peer:
      addressFamilies:
        - afi: ipv4
          safi: unicast
          advertisements:
            matchLabels:
              advertise: bgp
        - afi: ipv6
          safi: unicast
          advertisements:
            matchLabels:
              advertise: bgp
    instances:
      - name: frr
        localASN: 64512
        overrides:
          enabled: true
        peers:
          - name: frrv4
            peerASN: 64513
            peerAddress: 10.20.0.1
            peerConfigRef:
              name: bgp-peer-config
          - name: frrv6
            peerASN: 64513
            peerAddress: fd00:10:20::1
            peerConfigRef:
              name: bgp-peer-config
  pool:
    enabled: true
    blocks:
      - cidr: 172.30.255.0/24
      - cidr: fd00:ff::0/64
EOF
```

The node label matches the `advertise: bgp` selector — the same label
the k0s installer applies via `--labels=advertise=bgp`. Dual-stack
services need explicit fields:

```yaml
spec:
  type: LoadBalancer
  ipFamilyPolicy: PreferDualStack
  ipFamilies: [IPv4, IPv6]
```

## Flux

On the k0s cluster, Cilium, OpenEBS, and Flux are installed as part of
cluster creation
([config/cluster/cluster.yaml.tmpl](../config/cluster/cluster.yaml.tmpl));
kind has no such hook, so install Flux manually after Cilium is up:

```sh
helm upgrade --install --create-namespace --namespace sre flux \
  oci://ghcr.io/labsonline/charts/flux
```

## Verify

```sh
kubectl get nodes   # one control-plane node, Ready once Cilium is up
cilium status
```

## Teardown

```sh
kind delete cluster
```

The cluster name `kind` (the default, kubectl context `kind-kind`)
comes from [config/kind.example.yaml](../config/kind.example.yaml).
