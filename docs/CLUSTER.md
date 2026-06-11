# Cluster

Persistent k0s Kubernetes cluster managed with k0sctl — the second step
of the **persistent** sandbox path, after the VM is provisioned per
[AUTOINSTALL.md](AUTOINSTALL.md). The topology — hosts, SSH access, k0s
install flags, and the containerd systemd-cgroup drop-in — is declared
in [config/cluster/cluster.yaml](../config/cluster/cluster.yaml); k0sctl
connects to the listed hosts over SSH and converges them to that spec.
This is the long-lived alternative to the ephemeral kind cluster
described in [KIND.md](KIND.md) and [RUNBOOK.md](RUNBOOK.md). The infra
services ([FRR](FRR.md), [BIND9](BIND.md), [wg-easy](WIREGUARD.md)) run
directly inside the VM from the root [compose.yaml](../compose.yaml),
and workloads are deployed per [MANIFESTS.md](MANIFESTS.md).

## Prerequisites

- `k0sctl` and `kubectl` installed on the operator machine
- SSH reachability to every host in `cluster.yaml` with the key path,
  user, and port configured there (defaults: `~/.ssh/id_ed25519`,
  `admin`, port 22)
- [config/cluster/systemd.toml](../config/cluster/systemd.toml) present —
  k0sctl uploads it as a containerd drop-in during apply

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
