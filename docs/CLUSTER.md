# Cluster

Persistent k0s Kubernetes cluster managed with k0sctl — the second step
of the **persistent** sandbox path, after the VM is provisioned per
[AUTOINSTALL.md](AUTOINSTALL.md). The topology — hosts, SSH access, k0s
install flags, and the containerd systemd-cgroup drop-in — is declared
in [config/cluster/cluster.yaml.tmpl](../config/cluster/cluster.yaml.tmpl);
k0sctl connects to the listed hosts over SSH and converges them to that spec.
This is the long-lived alternative to the ephemeral kind cluster
described in [KIND.md](KIND.md) and [RUNBOOK.md](RUNBOOK.md). The infra
services ([Traefik](TRAEFIK.md), [NetBird](NETBIRD.md),
[Cosmian KMS](COSMIAN.md), [BIND9](BIND.md), [FRR](FRR.md)) run directly
inside the VM from their compose stacks under `config/`; the actual
Kubernetes workloads live in the separate `kubernetes` repo and are
deployed per its runbook.

## Prerequisites

- `k0sctl` and `kubectl` installed on the operator machine
- SSH reachability to the node with the user and key set in
  `cluster.env`, on port 22
- [config/cluster/systemd.toml](../config/cluster/systemd.toml) present —
  k0sctl uploads it as a containerd drop-in during apply
- `yq` (mikefarah v4) installed for the config render

## What gets deployed

One `controller+worker` node running k0s, single-stack IPv4 with the k0s
default pod and service networks, and kube-proxy disabled. k0s installs
three Helm charts: Cilium (which replaces kube-proxy), OpenEBS, and Envoy
Gateway with a GatewayClass named `envoy`. Flux is not installed.

The template keeps dual-stack, BGP with [FRR](FRR.md), the LoadBalancer
IP pool, Hubble and the OpenEBS LVM values commented out.

## Render the config

`cluster.yaml` is rendered from the template with yq (gitignored output).
The `i='$i'` prefix keeps the shell variable in the template's node-label
hook, which the substitution would otherwise reject as unset.
`cluster.env` refers to `DOMAIN_NAME`, so export it first:

```sh
cp config/cluster/cluster.example.env config/cluster/cluster.env   # fill in
export DOMAIN_NAME=sandbox.testplay.io
set -a; source config/cluster/cluster.env; set +a
i='$i' yq '(.. | select(tag == "!!str")) |= envsubst(nu)' \
  config/cluster/cluster.yaml.tmpl >config/cluster/cluster.yaml
```

Every variable in `cluster.example.env` must be defined, although the
IPv6, BGP and nodePort values are only used by commented-out settings.

> [!NOTE]
> Re-enabling BGP also requires `cilium.bgpControlPlane.enabled: true`
> in the Cilium values (see [KIND.md](KIND.md#cilium)).

## Deploy

```sh
# Apply cluster configuration
k0sctl apply -c config/cluster/cluster.yaml

# Generate kubeconfig
k0sctl kubeconfig -c config/cluster/cluster.yaml > kubeconfig.yaml
export KUBECONFIG=$PWD/kubeconfig.yaml
```

`k0sctl apply` is idempotent: re-run it after editing `cluster.yaml` to
converge the hosts to the new spec.

## Verify

```sh
kubectl get nodes -o wide   # every host Ready
kubectl get pods -A         # kube-system settled
```

## Teardown

```sh
k0sctl reset -c config/cluster/cluster.yaml
```

> [!CAUTION]
> `k0sctl reset` uninstalls k0s from every host and deletes all cluster
> state, including workloads and their persistent data on the nodes.
