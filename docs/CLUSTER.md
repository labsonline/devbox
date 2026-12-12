# Cluster

Persistent k0s Kubernetes cluster managed with k0sctl — the second step
of the **persistent** sandbox path, after the VM is provisioned per
[AUTOINSTALL.md](AUTOINSTALL.md). The topology — hosts, SSH access, k0s
install flags, and the containerd systemd-cgroup drop-in — is declared
in [config/cluster/cluster.yaml](../config/cluster/cluster.yaml); k0sctl
connects to the listed hosts over SSH and converges them to that spec.
This is the long-lived alternative to the ephemeral kind cluster
described in [KIND.md](KIND.md) and [RUNBOOK.md](RUNBOOK.md). The infra
services ([Traefik](TRAEFIK.md), [NetBird](NETBIRD.md),
[Cosmian KMS](COSMIAN.md), [BIND9](BIND.md), [FRR](FRR.md)) run directly
inside the VM from their compose stacks under `config/`; the actual
Kubernetes workloads live in the separate `kubernetes` repo and are
deployed per its runbook.

## Prerequisites

- `k0sctl` and `kubectl` installed on the operator machine
- SSH reachability to every host in `cluster.yaml` with the key path,
  user, and port configured there (defaults: `~/.ssh/id_ed25519`,
  `admin`, port 22)
- [config/cluster/systemd.toml](../config/cluster/systemd.toml) present —
  k0sctl uploads it as a containerd drop-in during apply
- `yq` (mikefarah v4) installed for the config render

## Render the config

`cluster.yaml` is rendered from
[cluster.yaml.tmpl](../config/cluster/cluster.yaml.tmpl) (gitignored
output, same pattern as `config/bind` and `config/frr`, but rendered
with yq instead of envsubst): yq substitutes `${VAR}` in every string
scalar and, when `CLUSTER_BGP_PASSWORD_B64` is empty, prunes the BGP
auth stanza — the `bgp-cred` Secret file entry and the cilium
`authSecretRef`.

```sh
cp config/cluster/cluster.example.env config/cluster/cluster.env   # edit addresses/secrets
set -a; source config/cluster/cluster.env; set +a
yq '(.. | select(tag == "!!str")) |= envsubst(nu) |
  with(select(strenv(CLUSTER_BGP_PASSWORD_B64) == "");
    del(.spec.hosts[0].files[] | select(.name == "bgp-cred")) |
    (.spec.k0s.config.spec.extensions.helm.charts[] | select(.name == "cilium") | .values) |=
      (from_yaml | del(.cilium.bgp.peer.authSecretRef) | to_yaml))' \
  config/cluster/cluster.yaml.tmpl >config/cluster/cluster.yaml
```

> [!IMPORTANT]
> for **kcm**, remove fluxcd helmchart extension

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
