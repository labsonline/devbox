# Kind

Ephemeral dual-stack single-node kind cluster — the disposable
counterpart to the k0s cluster in [CLUSTER.md](CLUSTER.md). The cluster
config ([config/kind.yaml](../config/kind.yaml)) disables the default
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

These subnets are the single source of truth for BGP peering: they match
the `FRR_*` defaults in [example.env](../example.env) (`10.20.0.0/16`,
router-id `10.20.0.1`), the peer addresses in
[hack/sandbox/cilium-bgp.yaml](../hack/sandbox/cilium-bgp.yaml)
(`10.20.0.1` / `fd00:10:20::1`), and the
[RUNBOOK.md](RUNBOOK.md#address-plan) address plan. If you change them,
change all three together.

## Cluster

```sh
kind create cluster --config config/kind.yaml
```

The node stays `NotReady` until Cilium is installed — expected with
`disableDefaultCNI: true`.

### Lifting values from cluster.yaml

[config/kind.yaml](../config/kind.yaml) is not tuned by hand — its
values are lifted from the persistent k0s cluster's
[config/cluster/cluster.yaml](../config/cluster/cluster.yaml)
(`spec.k0s.config.spec`) so the ephemeral cluster mirrors what runs in
the VM. When `cluster.yaml` changes, lift the new values across:

| cluster.yaml                                 | kind / Cilium counterpart            |
| -------------------------------------------- | ------------------------------------ |
| `network.podCIDR` + `dualStack.IPv6podCIDR`  | `networking.podSubnet`               |
| `network.serviceCIDR` + `IPv6serviceCIDR`    | `networking.serviceSubnet`           |
| `network.dualStack.enabled`                  | `networking.ipFamily: dual`          |
| `network.kubeProxy.disabled`                 | `networking.kubeProxyMode: none`     |
| `featureGates`                               | `featureGates`                       |
| cilium values (`kubeProxyReplacement`, …)    | `hack/sandbox/cilium-values.yaml`    |
| cilium `k8sServiceHost` (node address)       | node IPv4 at install time, see below |

One adaptation: the lifted `/112` IPv6 pod CIDR is smaller than
kubeadm's default `/64` per-node mask, so `kind.yaml` carries a
`kubeadmConfigPatches` entry setting `node-cidr-mask-size-ipv6: "120"`.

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
plane advertises LoadBalancer IPs to FRR. `k8sServiceHost` is set to
the node IPv4 [retrieved above](#node-addresses) — the same
node-address pattern `cluster.yaml` uses for the k0s cluster:

```sh
cilium install --version 1.17.4 -f hack/sandbox/cilium-values.yaml \
  --set k8sServiceHost="$NODE_IPV4"
cilium status --wait
kubectl apply -f hack/sandbox/cilium-bgp.yaml -f hack/sandbox/lb-pool.yaml
```

`cilium-bgp.yaml`: the node opens v4 + v6 eBGP sessions to `10.20.0.1` /
`fd00:10:20::1` (FRR), advertising LoadBalancer IPs. `lb-pool.yaml`: the
dual-stack pool — the only prefixes wg clients get.

Dual-stack services need explicit fields:

```yaml
spec:
  type: LoadBalancer
  ipFamilyPolicy: PreferDualStack
  ipFamilies: [IPv4, IPv6]
```

## Flux

On the k0s cluster, Cilium, OpenEBS, and Flux are installed as part of
cluster creation ([config/cluster/cluster.yaml](../config/cluster/cluster.yaml));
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
comes from [config/kind.yaml](../config/kind.yaml).
