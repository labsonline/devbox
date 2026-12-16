# Kind

Ephemeral single-node kind cluster — the disposable counterpart to the
k0s cluster in [CLUSTER.md](CLUSTER.md). The cluster config
([config/kind.example.yaml](../config/kind.example.yaml)) is IPv4-only and
disables the default CNI and kube-proxy: Cilium provides both, plus the
BGP control plane that peers with [FRR](FRR.md). Commands below use
docker; on podman, substitute `podman network create` and prefix
`kind create cluster` with `KIND_EXPERIMENTAL_PROVIDER=podman` (host
preparation in [PODMAN.md](PODMAN.md)). See [RUNBOOK.md](RUNBOOK.md) for
the full environment sequence.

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

These subnets drive BGP peering. Use them for `FRR_ROUTER_ID`
(`10.20.0.1`) and `FRR_LISTEN_RANGE` (`10.20.0.0/16`) in `frr.env`, and
for the peer address in the Cilium values [below](#cilium). If you change
them, change all of these and the
[address plan](RUNBOOK.md#address-plan) together.

## Cluster

Copy the committed example to the gitignored `config/kind.yaml` and
adjust it if needed:

```sh
cp config/kind.example.yaml config/kind.yaml
kind create cluster --config config/kind.yaml
```

The node stays `NotReady` until Cilium is installed — expected with
`disableDefaultCNI: true`.

The config maps ports `80` and `443` of the node to every host interface.
Remove `extraPortMappings` if something else on the container host, such
as [Traefik](TRAEFIK.md), already uses those ports.

### Dual-stack

To run dual-stack, uncomment `ipFamily`, `podSubnet` and `serviceSubnet`
in `config/kind.yaml` before creating the cluster, then add the IPv6
equivalents to the Cilium values (`ipv6.enabled`, an `ipv6` address
family, a peer at `fd00:10:20::1` and a pool block) and set
`FRR_LISTEN_RANGE_V6`.

### Optional settings

[kind.example.yaml](../config/kind.example.yaml) keeps these commented
out. Uncomment them in `config/kind.yaml` before creating the cluster, and
remove the `{}` or `[]` after the parent key.

| Setting                   | Effect                                      | Also needed                                                          |
| ------------------------- | ------------------------------------------- | -------------------------------------------------------------------- |
| `featureGates`            | Enables `UserNamespacesSupport`             | Nothing                                                              |
| `containerdConfigPatches` | Adds a local registry mirror, keeps layers  | A registry on port 5000 for the mirror                               |
| Node `labels`             | Labels the node for OpenStack workloads     | Nothing; `advertise: bgp` has no effect with the values below        |
| `extraMounts`             | Mounts the Docker socket or an audit policy | The socket gives pods control of the host; no policy file is shipped |
| `kubeadmConfigPatches`    | API audit logging, wider nodePort range     | An audit policy mounted by `extraMounts`; untested                   |

### Node address

The node's IPv4 address is Cilium's `k8sServiceHost`:

```sh
NODE_IPV4=$(kubectl get nodes -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}' |
  tr ' ' '\n' | grep -v ':') # a dual-stack node also has an IPv6 address
```

On the [network above](#networks) it is normally `10.20.0.2`.

## Cilium

Cilium replaces the disabled CNI and kube-proxy, and its BGP control
plane advertises LoadBalancer IPs to FRR. It installs from the same OCI
chart the k0s cluster uses (`oci://ghcr.io/labsonline/charts/cni`), which
creates the BGP and LB pool resources with post-install jobs:

```sh
helm upgrade --install cilium oci://ghcr.io/labsonline/charts/cni \
  --namespace kube-system --version 1.1.0 -f - <<EOF
cilium:
  enabled: true
  kubeProxyReplacement: true
  k8sServiceHost: ${NODE_IPV4}
  k8sServicePort: 6443
  operator:
    replicas: 1
  nodePort:
    addresses:
      - 10.20.0.0/16
  bgpControlPlane:
    enabled: true
  bgp:
    enabled: true
    advert:
      service:
        # Advertise every Service; the chart default only matches proxies.
        selector:
          matchExpressions:
            - key: advertise-excluded
              operator: NotIn
              values: ["true"]
    peer:
      addressFamilies:
        - afi: ipv4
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
  pool:
    enabled: true
    blocks:
      - cidr: 172.30.255.0/24
EOF
```

The `advertise: bgp` labels select the advertisement object the chart
creates; no node label is needed.

## Flux

Neither cluster installs Flux on its own. To add it, run this after
Cilium is up:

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
