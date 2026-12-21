# Clusters

The [`cluster`](../cluster/README.md) module creates a Kubernetes cluster with one of three engines, chosen by `distribution`:

| Distribution | Where it runs                                            | Use it for                                        |
| ------------ | -------------------------------------------------------- | ------------------------------------------------- |
| `kind`       | A Docker container on your workstation (the default)     | The local sandbox, on Docker or Podman            |
| `apple`      | Lightweight VMs from Apple's `container cluster` (macOS) | The local sandbox without Docker                  |
| `k0s`        | Machines you already have, over SSH with `k0sctl`        | The persistent cluster on the hosts you installed |

Settings that belong to another engine are ignored, so a root can switch engines by changing `distribution`. Every engine writes its kubeconfig to `kubeconfig_path` and leaves `~/.kube/config` alone:

```bash
export KUBECONFIG="$PWD/kubeconfig.yaml"
kubectl get nodes
```

## Common settings

Which engine a setting applies to is in the second column. The [module README](../cluster/README.md) lists every input.

| Input                     | Engines     | Effect                                                                          |
| ------------------------- | ----------- | ------------------------------------------------------------------------------- |
| `disable_default_cni`     | kind, apple | Leave the nodes `NotReady` until you install a CNI, such as Cilium              |
| `kube_proxy_mode`         | kind        | Set to `none` when Cilium replaces kube-proxy                                   |
| `service_node_port_range` | all         | The API server's NodePort range, opt-in, such as `1-32767`                      |
| `enable_audit`            | all         | API server audit logging                                                        |
| `enable_dnsmasq`          | all         | dnsmasq answers for `dnsmasq_domain` and its subdomains with the node's address |
| `node_labels`             | kind, apple | Labels on the node. On k0s the `advertise=bgp` label comes from `enable_bgp`    |

## kind

kind is the default. It needs Docker, or [Podman](podman.md) presented as Docker. The module can create the Docker network, so its gateway is a known address for FRR:

```hcl
module "cluster" {
  source = "git::https://github.com/labsonline/devbox.git//cluster?ref=main"

  network_label   = "kind.example.com"
  kubeconfig_path = "${path.root}/../kubeconfig.yaml"
}
```

A cluster that Cilium and Envoy Gateway take over:

```hcl
module "cluster" {
  source = "git::https://github.com/labsonline/devbox.git//cluster?ref=main"

  network_label   = "kind.example.com"
  kubeconfig_path = "${path.root}/../kubeconfig.yaml"

  disable_default_cni     = true
  kube_proxy_mode         = "none"
  service_node_port_range = "1-32767"
  enable_audit            = true
  enable_dnsmasq          = true
  dnsmasq_domain          = "sandbox.example.com"

  port_mappings = [
    { container_port = 80, host_port = 80 },
    { container_port = 443, host_port = 443 },
  ]

  node_labels = {
    advertise = "bgp"
  }
}
```

The API server is published on `127.0.0.1:6443`. Two clusters on one host need different `api_server_port` values. Leave `port_mappings` empty when Traefik already holds ports 80 and 443 on the host. `containerd_config_patches` adds a registry mirror:

```hcl
containerd_config_patches = [
  <<-TOML
  [plugins."io.containerd.grpc.v1.cri".registry.mirrors."localhost:5000"]
    endpoint = ["http://localhost:5000"]
  TOML
]
```

By default the module reuses an existing unmanaged `kind` Docker network, and creates its own if there is none. Set `create_network` to force either, and `subnet` (and `subnet_v6` for dual-stack) to choose the address range of a network it creates.

> [!WARNING]
> `mount_docker_socket = true` lets any pod that reaches the socket control the host's Docker. Leave it off unless a workload needs it.

## Apple

The `apple` engine runs the nodes as VMs with Apple's `container cluster`, so Docker is not involved. It needs `container` 1.7 or later. Size the nodes with the `apple` object:

```hcl
module "cluster" {
  source = "git::https://github.com/labsonline/devbox.git//cluster?ref=main"

  distribution    = "apple"
  name            = "sandbox"
  kubeconfig_path = "${path.root}/../kubeconfig.yaml"
  network_label   = "apple.example.com"

  apple = {
    cpus    = 4
    memory  = "16g"
    workers = [{ count = 2 }]
  }

  disable_default_cni     = true
  service_node_port_range = "1-32767"
  enable_dnsmasq          = true
  dnsmasq_domain          = "sandbox.example.com"
}
```

The settings that map to the CLI apply: `node_image`, `disable_default_cni`, `node_labels`, `enable_audit`, `enable_dnsmasq` and `service_node_port_range`. Mounts, kubeadm and containerd patches, port mappings, subnets, the Docker socket and admission are kind or k0s features and are ignored. Changing the node count or size replaces the cluster.

The context is read from the kubeconfig the CLI writes, and `network_gateway` is the gateway of its vmnet network. A `container cluster list` that fails is an error, never an empty list, and a stopped cluster is deleted and created again with a warning (the CLI has no `cluster start`). `service_node_port_range` has no default on purpose: opt in when something needs low NodePorts. [Apple container](apple-container.md) explains how to resolve the node's DNS on macOS.

## k0s

The `k0s` engine installs [k0s](https://k0sproject.io/) on hosts you can reach over SSH, typically the machines you installed with [`machine/redfish`](usage-redfish.md). It needs `k0sctl` on `PATH` and passwordless `sudo` on every host.

```hcl
module "cluster" {
  source = "git::https://github.com/labsonline/devbox.git//cluster?ref=main"

  distribution    = "k0s"
  network_label   = "k0s.example.com"
  kubeconfig_path = "${path.root}/../kubeconfig.yaml"
  output_dir      = "${path.root}/../"

  k0s = {
    version          = "v1.37.4+k0s.0"
    external_address = "sandbox.example.com"
    ssh_key_path     = "~/.ssh/id_ed25519"

    hosts = [{
      address   = "192.0.2.10"
      role      = "controller+worker"
      user      = "admin"
      no_taints = true
    }]
  }

  enable_audit      = true
  enable_admission  = true
  enable_dnsmasq    = true
  dnsmasq_domain    = "sandbox.example.com"
  dnsmasq_interface = "oam"

  # The identity that may change the objects the admission policy locks.
  admission_gitops_user      = "system:serviceaccount:projectsveltos:sveltos-applier"
  admission_breakglass_group = "sandbox:breakglass"
}
```

The module renders a `cluster.yaml` into `output_dir`, runs `k0sctl apply`, and fetches the kubeconfig with mode 0600. The rendered file holds SSH key paths, and with `vrrp_auth_pass` or `bgp_password_b64` set it holds those secrets too, so keep `output_dir` out of git. A host's SSH port is `ssh_port` (default 22). `terraform destroy` runs `k0sctl reset --force`, which removes k0s from every host.

One host answers dnsmasq: `enable_dnsmasq` runs a single dnsmasq per host, so a second cluster on the same host conflicts on port 53. With `enable_admission`, `admission_gitops_user = null` removes the GitOps exemption, so nobody can change the locked objects through the API. The policy is a static manifest, so lifting it takes access to the controller host, which `kubectl debug` does not give. `admission_breakglass_group` only skips the `deny-node-access-pods` policy, so keep that group reachable if you need it.

Host roles are `controller`, `controller+worker` and `worker`. `external_address` is the name clients use for the API and goes into the certificate; it defaults to the first virtual IP, or the controller's address.

### What gets installed

With `network_provider = "custom"` (the default), k0s installs Cilium from a Helm chart and replaces kube-proxy. Beyond that, three switches add platform pieces, and each takes Helm values to merge over the defaults:

| Input              | Installs                                                                       | Values input     |
| ------------------ | ------------------------------------------------------------------------------ | ---------------- |
| `enable_openebs`   | OpenEBS with hostpath volumes (or `openebs_lvm`, `openebs_zfs`). On by default | `openebs_values` |
| `enable_envoy`     | The Gateway API and Envoy Gateway. On by default                               | `envoy_values`   |
| `enable_admission` | PodSecurity and ValidatingAdmissionPolicy objects                              | `admission_*`    |

`cilium_values` merges over the generated Cilium values. Any other `network_provider`, such as `calico`, goes to k0s as is, and then no Cilium is installed.

### High availability

Two or more controllers need `k0s.vrrp`: k0s load-balances the API with keepalived and multicast VRRP across virtual IPs, and Cilium talks to the first one.

```hcl
k0s = {
  version = "v1.37.4+k0s.0"
  vrrp = {
    virtual_ips = ["172.16.0.100/16"]
    interface   = "oam"
  }
  hosts = [
    { address = "172.16.0.11", role = "controller" },
    { address = "172.16.0.12", role = "controller" },
    { address = "172.16.0.13", role = "controller" },
  ]
}
```

Set `vrrp_auth_pass` (1 to 8 characters). It only prevents accidental clashes between clusters, and it lands in the state and in `cluster.yaml`.

### Dual stack

Set `k0s.dual_stack = {}` and give every controller an `address_v6`. The defaults are `10.244.0.0/16` and `10.96.0.0/12` for IPv4, and `fd00:10:244::/112` and `fd00:10:96::/108` for IPv6.

### BGP with FRR

`enable_bgp` is a k0s feature. On kind the BGP peering is configured by the workload repository ([`kubebox`](https://github.com/labsonline/kubebox)) against the kind gateway of the [address plan](runbook.md#address-plan). Cilium's BGP control plane can advertise the cluster's LoadBalancer addresses to an FRR router, so the host can reach them. Set `enable_bgp`, `bgp.peer_ipv4` and, with dual stack, `bgp.peer_ipv6`:

```hcl
enable_bgp = true

bgp = {
  local_asn   = 64513        # the cluster, the default
  peer_asn    = 64512        # FRR, the default
  peer_ipv4   = "192.0.2.10" # FRR's router_id: an address of the FRR host that the nodes reach
  pool_blocks = ["172.30.255.0/24"]
}
```

On the FRR side, the ASNs mirror these: [FRR](../service/frr/README.md)'s `local_asn` defaults to 64512 and its `peer_asn` to 64513, because each module names the ASNs from its own side. Change them on both sides together. `router_id` must be an address the nodes can reach. Set `bgp_password_b64` here and `bgp_password` on FRR to authenticate the sessions: `bgp_password_b64` is the base64 of FRR's `bgp_password`, for example `echo -n "$password" | base64`. `pool_blocks` are the pools Cilium hands out; IPv6 blocks apply only with dual stack. When both modules live in one root, `bgp = merge(module.frr.bgp, { pool_blocks = ["172.30.255.0/24"] })` passes FRR's side (its `peer_asn` as `local_asn`, its `local_asn` as `peer_asn` and its router id as `peer_ipv4`) and adds `pool_blocks`.

## Outputs

| Output            | Meaning                                                                                  |
| ----------------- | ---------------------------------------------------------------------------------------- |
| `context_name`    | The kubectl context. `null` for k0s: `k0sctl` chooses it, so read it from the kubeconfig |
| `kubeconfig_path` | The kubeconfig the module wrote                                                          |
| `endpoint`        | The API server URL                                                                       |
| `network_gateway` | FRR's router ID and the Cilium BGP peer address. `null` for k0s                          |

When the cluster is up, hand off to the separate [`kubebox`](https://github.com/labsonline/kubebox) repository, which holds the workloads and the k0rdent `ServiceTemplate`. The [runbook](runbook.md#hand-off-to-the-workloads) says where.
