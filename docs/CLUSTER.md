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

## Optional settings

The [template](../config/cluster/cluster.yaml.tmpl) keeps these commented
out. Uncomment one, set its variables in `cluster.env`, and render again.
Where a key reads `[]` (`featureGates`), remove the `[]` as well. None of
these have been tested.

| Setting                                    | Effect                                        | Also needed                                                               |
| ------------------------------------------ | --------------------------------------------- | ------------------------------------------------------------------------- |
| `privateAddress`, `privateInterface`       | Uses the `oam` interface for cluster traffic  | A node with an `oam` interface                                            |
| `--node-ip` kubelet argument, IPv6 SAN     | Gives the node IPv4 and IPv6 addresses        | `CLUSTER_NODE_IPV6`; replace the existing `--kubelet-extra-args`          |
| `podCIDR`, `serviceCIDR`, `dualStack`      | Sets the pod and service networks, dual-stack | The `--node-ip` argument and `cilium.ipv6.enabled`                        |
| `onlyBindToAddress`, `etcd.peerAddress`    | Binds the API and etcd to the node address    | Nothing                                                                   |
| `service-node-port-range`                  | Allows nodePorts from 1                       | Nothing                                                                   |
| `featureGates`                             | Enables `UserNamespacesSupport`               | Nothing                                                                   |
| `cilium.hubble`                            | Deploys Hubble relay and UI                   | Nothing                                                                   |
| `cilium.nodePort`, `bpf.hostLegacyRouting` | Limits nodePort addresses; routes via host    | `CLUSTER_NODEPORT_RANGE_V4` and `_V6` set to CIDRs                        |
| `cilium.bgp` and `cilium.pool`             | Peers with FRR and assigns LoadBalancer IPs   | `bgpControlPlane.enabled: true`, `CLUSTER_BGP_PEER_*`, an advert selector |
| `bgp-cred` file and `authSecretRef`        | Authenticates the BGP session                 | `CLUSTER_BGP_PASSWORD_B64`; the same password in `frr.conf.tmpl`          |
| OpenEBS `values`                           | Uses LVM volumes from `openebs-vg`            | The volume group on the node ([AUTOINSTALL.md](AUTOINSTALL.md))           |
| Envoy `proxies` and `parametersRef`        | Serves the gateway on nodePorts 80 and 443    | `service-node-port-range`                                                 |
| Envoy `deployment`                         | Sets gateway controller resources             | Values for `resources`                                                    |

The advertisement selector is shown with the other BGP values in
[KIND.md](KIND.md#cilium). The `advertise=bgp` install flag only labels
the node, and Cilium does not need it.

## Audit and admission control

The template can turn on API server auditing and two admission controls. All
of it is commented out by default and has been validated on a sandbox
cluster, except the `protect.yaml` rule for new namespaces, which has not
run on a cluster yet.

| File                                               | Purpose                                                                  |
| -------------------------------------------------- | ------------------------------------------------------------------------ |
| [policy.yaml](../config/cluster/policy.yaml)       | Audit policy                                                             |
| [config.yaml](../config/cluster/config.yaml)       | Pod Security defaults (`baseline`) and the static policy directory       |
| [protect.yaml](../config/cluster/protect.yaml)     | Static policy that locks protected admission objects and PSA labels      |
| [vap.yaml](../config/cluster/vap.yaml)             | Policy against host access from pods, applied through the API            |

To enable it, uncomment the four `audit-*` and `admission-*` entries under
`files` and the six matching `extraArgs` in the template, then render and
deploy. The static policy needs Kubernetes 1.37, or 1.36 with the
`ManifestBasedAdmissionControlConfig` feature gate.

Apply the host access policy once the cluster is up:

```sh
kubectl apply -f config/cluster/vap.yaml
```

> [!WARNING]
> With `protect.yaml` active, nobody can update or delete the objects in
> `vap.yaml`, and nobody can change a namespace's
> `pod-security.kubernetes.io/enforce` label. Set that label when you create
> the namespace: only the infrastructure namespaces of `vap.yaml` can be
> created with a level other than `baseline` or `restricted`. To change
> either, first remove `/etc/k0s/admission/policies/protect.yaml` from the
> node.

The Pod Security defaults exempt `kube-system`, where the three charts are
installed, but not `kyverno` or `falco`: label those namespaces when you
create them. `protect.yaml` has no namespace exemption.

`vap.yaml` exempts its infrastructure namespaces, `kube-system` included,
from the host access rule only. It still denies interactive pods with host
access in every namespace, users setting `nodeName`, and ephemeral
containers in those namespaces.

Four limits to know about:

- `vap.yaml` does not cover `pods/binding`, so anyone allowed to create
  bindings can still choose a pod's node.
- The `nodeName` rule skips every user name that starts with `system:`,
  which includes all service accounts.
- `protect.yaml` does not check namespace deletion. Anyone allowed to
  delete and create namespaces can turn a `restricted` one into a
  `baseline` one, or recreate an infrastructure namespace as `privileged`.
- The audit log records pod specs in full, including inline environment
  values. Restrict access to it.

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
