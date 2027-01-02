# cluster

**Module:** `cluster`
**Source:** `git::https://github.com/labsonline/devbox.git//cluster?ref=main`
**Requires:** Terraform >= 1.5; `local` ~> 2.5; `external` ~> 2.3; `docker` ~> 4.7; `kind` ~> 0.13

## Description

Creates a Kubernetes cluster for the sandbox with one of three engines, chosen by `distribution`. Variables that belong to the other engine are ignored.

- `kind` (default): a single-node [kind](https://kind.sigs.k8s.io/) cluster on a Docker network that the module can create, so the network's gateway is a known address for FRR and the Cilium BGP peering. Use it as the cluster for the infra services, or for development that does not need real machines.
- `k0s`: a [k0s](https://k0sproject.io/) cluster on machines you already have, installed with `k0sctl` over SSH. It can install Cilium with BGP peering, OpenEBS and Envoy Gateway, and run several controllers behind a keepalived virtual IP. Use it for the persistent cluster on the machines that the `machine` modules provision.

- `apple`: a cluster on macOS made with Apple's `container cluster`, where each node is a lightweight VM on a vmnet network. Use it to run the sandbox without Docker. It needs Apple's `container` CLI 1.7 or later, and `kubeconfig_path` receives the kubeconfig with mode 0600, so `~/.kube/config` is not touched.

The engines can leave the node without a CNI and without kube-proxy for Cilium, enable API audit logging, run dnsmasq so a domain and its subdomains resolve to the node, and set the API server's NodePort range. The kind engine also mounts the Docker socket and publishes node ports on the host.

## Usage

```hcl
module "cluster" {
  source = "git::https://github.com/labsonline/devbox.git//cluster?ref=main"

  network_label   = "kind.example.com"
  kubeconfig_path = "${path.root}/../kubeconfig.yaml"
}
```

Typical options, for a cluster that Cilium and Envoy Gateway will take over:

```hcl
module "cluster" {
  source = "git::https://github.com/labsonline/devbox.git//cluster?ref=main"

  network_label   = "kind.example.com"
  kubeconfig_path = "${path.root}/../kubeconfig.yaml"

  disable_default_cni     = true   # Cilium installs the CNI
  kube_proxy_mode         = "none" # and replaces kube-proxy
  service_node_port_range = "1-32767"
  enable_audit            = true
  enable_dnsmasq          = true
  dnsmasq_domain          = "sandbox.example.com"

  node_labels = {
    advertise = "bgp"
  }
}
```

### k0s

A k0s cluster is described by the `k0s` object: the k0s version, an SSH key, and a list of hosts with a role each. The module renders a `cluster.yaml` for `k0sctl` into `output_dir`, then runs `k0sctl apply` and fetches the kubeconfig.

```hcl
module "cluster" {
  source = "git::https://github.com/labsonline/devbox.git//cluster?ref=main"

  distribution    = "k0s"
  kubeconfig_path = "${path.root}/../kubeconfig.yaml"
  output_dir      = "${path.root}/../.k0sctl"
  network_label   = "k0s.example.com"

  k0s = {
    version      = "v1.37.4+k0s.0"
    ssh_key_path = "~/.ssh/id_ed25519"

    hosts = [
      { address = "192.0.2.10", role = "controller+worker", user = "ubuntu" },
    ]
  }

  enable_bgp = true
  bgp = {
    peer_ipv4 = "172.19.0.1"
  }

  service_node_port_range = "1-32767"
  enable_dnsmasq          = true
  dnsmasq_domain          = "sandbox.example.com"
}
```

### Apple

The `apple` object sizes the nodes. The settings that map to the CLI are applied: `node_image`, `disable_default_cni`, `node_labels`, `enable_audit`, `enable_dnsmasq` and `service_node_port_range`. The kind-only settings (mounts, kubeadm and containerd patches, port mappings, subnets, Docker socket) and `enable_admission` are ignored.

```hcl
module "cluster" {
  source = "git::https://github.com/labsonline/devbox.git//cluster?ref=main"

  distribution    = "apple"
  name            = "sandbox"
  kubeconfig_path = "${path.root}/../kubeconfig.yaml"
  network_label   = "apple.example.com"

  apple = {
    cpus    = 4
    memory  = "8g"
    workers = [{ count = 2 }]
  }

  disable_default_cni     = true # Cilium installs the CNI
  service_node_port_range = "1-32767"
  enable_dnsmasq          = true
  dnsmasq_domain          = "sandbox.example.com"
}
```

## Inputs

| Name                         | Type           | Default       | Required | Description                                                                                                                                                                                                                            |
| ---------------------------- | -------------- | ------------- | -------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `distribution`               | `string`       | `"kind"`      | No       | Cluster engine: "kind", "k0s" or "apple" (Apple's `container cluster`, macOS only). Variables for the other engines are ignored.                                                                                                       |
| `name`                       | `string`       | `"kind"`      | No       | Cluster name. The control-plane container is <name>-control-plane (kind) or <name> (apple).                                                                                                                                            |
| `node_image`                 | `string`       | `null`        | No       | kindest/node image, pinned by digest. null uses the provider's default.                                                                                                                                                                |
| `kubeconfig_path`            | `string`       | -             | Yes      | Where the module writes the cluster's kubeconfig. It never touches `~/.kube/config`.                                                                                                                                                   |
| `disable_default_cni`        | `bool`         | `false`       | No       | Leave the node NotReady until a CNI (Cilium) is installed.                                                                                                                                                                             |
| `kube_proxy_mode`            | `string`       | `"iptables"`  | No       | kube-proxy mode: iptables (kind's default), ipvs or none when Cilium replaces kube-proxy.                                                                                                                                              |
| `api_server_port`            | `number`       | `6443`        | No       | Host port of the Kubernetes API, bound to 127.0.0.1. Two clusters on one host need different ports.                                                                                                                                    |
| `enable_audit`               | `bool`         | `false`       | No       | API server audit logging, all or nothing: mounts files/policy.yaml, adds audit-log-path and audit-policy-file, and mounts the policy and log volumes.                                                                                  |
| `enable_admission`           | `bool`         | `false`       | No       | k0s only, Kubernetes 1.36 or later: PodSecurity and ValidatingAdmissionPolicy.                                                                                                                                                         |
| `enable_dnsmasq`             | `bool`         | `false`       | No       | Run dnsmasq on the node (kind) or on each controller host (k0s, in the k0sctl apply.before hook) so dnsmasq_domain and its subdomains resolve to its address.                                                                          |
| `dnsmasq_domain`             | `string`       | `"svc.local"` | No       | Domain dnsmasq answers for, with all its subdomains.                                                                                                                                                                                   |
| `dnsmasq_upstream`           | `string`       | `null`        | No       | IPv4 DNS server dnsmasq forwards to (kind and k0s).                                                                                                                                                                                    |
| `dnsmasq_interface`          | `string`       | `"eth0"`      | No       | k0s only: network interface whose IPv4 address dnsmasq answers with.                                                                                                                                                                   |
| `mount_docker_socket`        | `bool`         | `false`       | No       | Mount the host's /var/run/docker.sock into the node. Pods that reach it control the host's Docker.                                                                                                                                     |
| `service_node_port_range`    | `string`       | `null`        | No       | kube-apiserver --service-node-port-range, e.g. "1-32767". null keeps the default.                                                                                                                                                      |
| `network_label`              | `string`       | -             | Yes      | Docker label key set on the network this module creates. It tells a module-made network from one to reuse.                                                                                                                             |
| `create_network`             | `bool`         | `null`        | No       | null: create the "kind" Docker network unless an unmanaged one exists, then reuse it. true or false forces either. A reused network ignores subnet and subnet_v6.                                                                      |
| `subnet`                     | `object`       | see code      | No       | CIDR and gateway of the Docker network the module creates.                                                                                                                                                                             |
| `subnet_v6`                  | `object`       | `null`        | No       | Also switches the cluster to dual-stack.                                                                                                                                                                                               |
| `port_mappings`              | `list(object)` | `[]`          | No       | Node ports published on the host. Leave empty if Traefik already holds 80/443.                                                                                                                                                         |
| `containerd_config_patches`  | `list(string)` | `[]`          | No       | TOML patches merged into containerd's config, e.g. a registry mirror.                                                                                                                                                                  |
| `extra_mounts`               | `list(object)` | `[]`          | No       | Host paths mounted into the control-plane node. A relative host_path resolves against the directory Terraform runs in, so pass absolute paths.                                                                                         |
| `kubeadm_config_patches`     | `list(string)` | `[]`          | No       | YAML kubeadm patches for the control-plane node, e.g. API audit flags. Mount what they reference with extra_mounts.                                                                                                                    |
| `node_labels`                | `map(string)`  | `{}`          | No       | Labels set on the control-plane node.                                                                                                                                                                                                  |
| `admission_extra_namespaces` | `list(string)` | `[]`          | No       | k0s only, with enable_admission: namespaces added to kube-system.                                                                                                                                                                      |
| `admission_label_prefix`     | `string`       | `null`        | No       | k0s only, with enable_admission: prefix of the <prefix>/protected label that vap.yaml puts on its objects and protect.yaml locks. Must be a DNS subdomain.                                                                             |
| `admission_breakglass_group` | `string`       | `null`        | No       | k0s only, with enable_admission: group that skips the deny-node-access-pods policy in vap.yaml. null (default) leaves the policy unconditional.                                                                                        |
| `admission_gitops_user`      | `string`       | `null`        | No       | k0s only, with enable_admission: user allowed to change protected admission objects, not namespaces, e.g. system:serviceaccount:projectsveltos:sveltos-applier.                                                                        |
| `output_dir`                 | `string`       | `null`        | No       | k0s only: directory for the rendered cluster.yaml. It holds SSH key paths, so keep it out of git. null uses .k0sctl/ in the root module.                                                                                               |
| `k0s`                        | `object`       | `null`        | No       | Used only when distribution = "k0s". Needs k0sctl on PATH and SSH access with passwordless sudo on every host.                                                                                                                         |
| `apple`                      | `object`       | `null`        | No       | Used only when distribution = "apple". Needs Apple's `container` CLI (1.7 or later) on PATH.                                                                                                                                           |
| `vrrp_auth_pass`             | `string`       | `null`        | No       | VRRP password for k0s.vrrp, 1 to 8 characters. It only prevents accidental clashes between clusters; it is not a security feature. Sensitive.                                                                                          |
| `enable_bgp`                 | `bool`         | `false`       | No       | k0s only, needs network_provider = "custom": Cilium BGP control plane peering with bgp.peer_ipv4 (and peer_ipv6 when dual stack), an IP pool, and the advertise=bgp node label. Needs k0sctl 0.34.0+.                                  |
| `bgp`                        | `object`       | `{}`          | No       | Cilium BGP settings, used when `enable_bgp` is true: `local_asn` (the cluster, default 64513), `peer_asn` (FRR, default 64512), `peer_ipv4` (required), `peer_ipv6` and `pool_blocks`. The ASN defaults mirror those of `service/frr`. |
| `bgp_password_b64`           | `string`       | `null`        | No       | Base64 BGP session password. When set, a bgp-cred Secret is written to the controller's k0s manifests and referenced by Cilium. Sensitive.                                                                                             |
| `enable_openebs`             | `bool`         | `true`        | No       | k0s only: install the OpenEBS chart. Hostpath volumes by default; openebs_lvm and openebs_zfs switch to those engines instead.                                                                                                         |
| `openebs_lvm`                | `bool`         | `false`       | No       | Use OpenEBS LVM local PV (volume group openebs-vg) and turn hostpath off.                                                                                                                                                              |
| `openebs_zfs`                | `bool`         | `false`       | No       | Use OpenEBS ZFS local PV and turn hostpath off.                                                                                                                                                                                        |
| `enable_envoy`               | `bool`         | `true`        | No       | k0s only: install the Gateway API and Envoy Gateway chart. With service_node_port_range set, it also adds an EnvoyProxy that publishes node ports 80 and 443.                                                                          |
| `cilium_values`              | `any`          | `{}`          | No       | Values of the Cilium umbrella chart, so Cilium settings go under a `cilium` key. Merged over the generated values; see Notes.                                                                                                          |
| `openebs_values`             | `any`          | `{}`          | No       | Values of the storage umbrella chart, so OpenEBS settings go under an `openebs` key. Merge rules as `cilium_values`.                                                                                                                   |
| `envoy_values`               | `any`          | `{}`          | No       | Values of the Gateway API umbrella chart: Envoy settings go under `envoy`, CRD switches under `crds`. Merge rules as `cilium_values`.                                                                                                  |

## Outputs

| Name              | Description                                                                                                                            |
| ----------------- | -------------------------------------------------------------------------------------------------------------------------------------- |
| `context_name`    | kubectl context. null for k0s: k0sctl chooses the name, so read it from the kubeconfig. The apple engine reads it from the kubeconfig. |
| `kubeconfig_path` | Path of the written kubeconfig.                                                                                                        |
| `endpoint`        | URL of the Kubernetes API server.                                                                                                      |
| `network_gateway` | FRR's router id and the Cilium BGP peer address. The apple provider reports its vmnet network's gateway; null for k0s.                 |

## Resources Created

- `data.docker_network.existing` (data source)
- `data.external.network` (data source)
- `data.external.k0sctl` (data source)
- `data.external.container_cli` (data source)
- `data.external.apple_info` (data source)
- `docker_network.this`
- `kind_cluster.this`
- `terraform_data.kind_kubeconfig`
- `terraform_data.dnsmasq`
- `local_file.k0sctl`
- `terraform_data.k0s_apply`
- `terraform_data.k0s_cluster`
- `terraform_data.k0s_kubeconfig`
- `terraform_data.apple`
- `terraform_data.apple_node`

## Notes

- The module reuses an existing unmanaged `kind` Docker network when it finds one, and creates its own otherwise. `create_network` forces either choice. A reused network ignores `subnet` and `subnet_v6`, so `network_gateway` reports the existing gateway. The plan fails when the reused network has no IPv4 gateway, or no IPv6 subnet while `subnet_v6` is set.
- On k0s, `hosts[].address` is the SSH address and the default external address of a single controller. `private_address`, when set, is what the cluster itself uses for the API, etcd, node IPs and Cilium.
- Decide `network_label`, `create_network`, `subnet` and `subnet_v6` before the first apply. Changing them later can make Terraform remove or replace the network while the node is still attached: destroy the cluster first. A second instance of this module, or one that lost its state, sees the labelled `kind` network as its own and fails to create it again: set `create_network = false` there.
- `enable_dnsmasq` installs dnsmasq in the node with `apt` when it is missing, so the node needs internet access the first time. The node's address is written into the configuration once: after a node restart that changes the address, re-run the provisioner (`terraform apply -replace='module.cluster.terraform_data.dnsmasq[0]'`). `dnsmasq_domain` must be a lower-case domain name. On k0s, a host resolves the domain itself only when it runs systemd-resolved. Turning `enable_dnsmasq` off does not remove an installed dnsmasq: remove it by hand or recreate the cluster.
- Podman users should read the [Podman guide](../docs/podman.md) before running `kind` on a rootless machine.
- `mount_docker_socket` lets any pod that reaches the socket control the host's Docker. Leave it off unless a workload needs it.
- `service_node_port_range` is opt-in. Kubernetes' default range is 30000-32767. Set a wider one, such as `1-32767`, when a gateway like Envoy Gateway has to publish low ports through NodePorts.
- `kube_proxy_mode` is `iptables` (kind's default), `ipvs` or `none` (the kind provider has no nftables mode); use `none` together with `disable_default_cni` when Cilium replaces kube-proxy. The module waits for the nodes to be ready unless `disable_default_cni` is set.
- The network check, the `dnsmasq` provisioner and `docker exec` use the `docker` CLI and its current context, while the Terraform Docker provider uses its own `host`. Make them point at the same daemon, for example by exporting `DOCKER_HOST` and setting the provider's `host` to it.
- With `enable_audit` the API server writes `/var/log/kubernetes/kube-apiserver-audit.log` on the node, rotated at 100 MB, keeping 3 files for 7 days. `api_server_port` (default 6443) is bound to `127.0.0.1`: two clusters on one host need different ports.
- `kubeconfig_path` receives admin credentials: keep it out of git.
- The k0s engine needs `k0sctl` on `PATH` and SSH access with passwordless `sudo` on every host. `context_name` and `network_gateway` are `null` for k0s: `k0sctl` chooses the context name, and the BGP peer address is whatever you set in `bgp.peer_ipv4`.
- With several controllers, `k0s.vrrp` is required: k0s then load-balances the control plane with keepalived and multicast VRRP, and Cilium talks to the first virtual IP. `vrrp_auth_pass` only prevents accidental clashes between clusters.
- The rendered `cluster.yaml` holds SSH key paths, and `vrrp_auth_pass` and `bgp_password_b64` land in the Terraform state and in that file. Keep `output_dir` out of git.
- `k0s.network_provider = "custom"` installs Cilium from a Helm chart. Any other value, such as `calico`, is passed to k0s and no Cilium is installed, so `enable_bgp` then has no effect.
- `enable_bgp` turns on Cilium's BGP control plane. The `advertise=bgp` node label is set on every `apply`, so existing nodes get it too; turning `enable_bgp` off leaves the label on the nodes (`kubectl label node <name> advertise-` removes it).
- Host install flags, such as the `--node-ip` that `dual_stack` adds, reach existing hosts as well: `k0sctl apply` reinstalls k0s on a host whose flags changed and restarts it.
- `admission_gitops_user` exempts one user from the lock on protected admission objects only. Nobody can change a namespace's PSA `enforce` label through the API, and only namespaces in `admission_extra_namespaces` (and `kube-system`) can be created with a weaker level.
- `enable_openebs` installs OpenEBS with hostpath volumes by default, `enable_envoy` installs the Gateway API and Envoy Gateway, and `enable_admission` adds PodSecurity and ValidatingAdmissionPolicy objects. The `cilium_values`, `openebs_values` and `envoy_values` inputs merge over the generated Helm values.
- On the k0s engine `dnsmasq_domain` and `dnsmasq_interface` are validated names, because they are written into a command that runs with `sudo` on the hosts. `k0s.hosts[].ssh_port` sets the SSH port of a host (default 22), and `k0s.hosts[].bastion` reaches it through a jump host.
- `enable_admission` turns on the `ManifestBasedAdmissionControlConfig` feature gate for `kube-apiserver` only: the static `staticManifestsDir` policies need it until Kubernetes 1.37 makes it the default, and kubelet rejects gates it does not know. The API server reads its admission configuration at start, so after changing `admission_extra_namespaces` restart the controllers' `k0scontroller` service, or confirm on a cluster that your k0s version picks the change up. Only `kube-system` is exempt by default.
- `konnectivity-server` is disabled on controllers when every host is a controller or a controller+worker, the topology this module supports. With a worker-only host it stays enabled, so the controllers can reach that worker.
- `terraform destroy` runs `k0sctl reset --force`, which removes k0s from every host. If `k0sctl apply` fails partway, the hosts can be half-installed and there is no resource to tear them down: run `k0sctl reset --force --config <output_dir>/cluster.yaml` by hand, then apply again.
- The `*_values` inputs are the values of three umbrella charts, which pass each top-level key to a subchart. Start with that key, or Helm ignores the setting without an error: `cilium` for `cilium_values`, `openebs` for `openebs_values`, and `envoy` or `crds` for `envoy_values`. For example:

  ```hcl
  cilium_values  = { cilium = { hubble = { relay = { enabled = true } } } }
  openebs_values = { openebs = { "localpv-provisioner" = { hostpathClass = { isDefaultClass = false } } } }
  envoy_values   = { envoy = { deployment = { replicas = 2 } } }
  ```

- Overrides merge over the generated values down to the keys of a section: in `cilium.bgp.peer`, `cilium` is the chart key, `bgp` the section and `peer` its key. The keys of a section are merged, but each one you set replaces the generated value as a whole, including maps and lists. For example, `cilium_values = { cilium = { bgp = { peer = { gracefulRestart = true } } } }` drops the generated `authSecretRef` and `addressFamilies`, so repeat whatever you want to keep. Helm still applies the chart's own defaults underneath.
- Add `.k0sctl/` (the default `output_dir`) to `.gitignore`: `cluster.yaml` carries the VRRP password and the BGP secret. This repository already ignores it.
- The Apple engine patches the API server inside the nodes with `container exec`: the NodePort range, audit logging and the node labels, and dnsmasq with a `127.0.0.1` entry first in the node's `/etc/resolv.conf`. Because the nodes are VMs, changing the node count or size replaces the cluster. `network_gateway` is the gateway of the cluster's vmnet network, and `context_name` is the `current-context` of the kubeconfig, which the module sets to the cluster's name.
- The Apple port range is opt-in on purpose: `service_node_port_range` has no default, so set it when a gateway needs low NodePorts. The module manages three API server flags (`service-node-port-range` and the two audit flags) and the audit mounts: it replaces a changed value, removes what the spec no longer asks for, and waits until the running API server shows exactly the requested flags. Turning `enable_dnsmasq` off does not uninstall dnsmasq from a running node.
- A setting the module was asked for and cannot apply, such as a node label without `kubectl` on `PATH`, fails the apply instead of being skipped. So does a node that `container exec` cannot reach, so that a removed setting is retried on the next apply. A `container cluster list` that fails or prints unreadable output is an error too, so a CLI hiccup never reads as "no cluster" and nothing is deleted or recreated on it. The CLI has no `cluster start`, so a stopped cluster is deleted and created again with a warning, and its state is lost.
- `destroy` deletes the cluster and the kubeconfig file. A failed create removes only the partial cluster of that run; set `CONTAINER_DRIVER_KEEP=1` to keep it for inspection.
- The kind settings `port_mappings`, `containerd_config_patches`, `extra_mounts`, `kubeadm_config_patches`, `mount_docker_socket`, `enable_admission`, `subnet_v6`, `create_network`, a `subnet` other than the default and a `kube_proxy_mode` other than `iptables` and an `api_server_port` other than 6443 have no effect on the Apple engine, and a check lists the ones you set.
- Run the driver's tests with `uv run python -m unittest discover -s scripts`.
