# cluster

**Module:** `cluster`
**Source:** `git::https://github.com/labsonline/devbox.git//cluster?ref=main`
**Requires:** Terraform >= 1.4; `docker` ~> 4.7; `kind` ~> 0.13; `external` ~> 2.3

## Description

Creates a local Kubernetes cluster for the sandbox. This layer provides the `kind` distribution: a single-node [kind](https://kind.sigs.k8s.io/) cluster on a Docker network that the module can create, so the network's gateway is a known address for FRR and the Cilium BGP peering. Use it as the cluster for the infra services, or for development that does not need real machines.

The module can leave the node without a CNI and without kube-proxy for Cilium, enable API audit logging, run dnsmasq inside the node so a domain and its subdomains resolve to the node, mount the Docker socket, and publish node ports on the host.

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

## Inputs

| Name                        | Type           | Default        | Required | Description                                                                                                                                                       |
| --------------------------- | -------------- | -------------- | -------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `name`                      | `string`       | `"kind"`       | No       | Name of the cluster. The kubeconfig context is `kind-<name>`.                                                                                                     |
| `node_image`                | `string`       | `null`         | No       | kindest/node image, pinned by digest. null uses the provider's default.                                                                                           |
| `kubeconfig_path`           | `string`       | -              | Yes      | Where the module writes the cluster's kubeconfig. It never touches `~/.kube/config`.                                                                              |
| `disable_default_cni`       | `bool`         | `false`        | No       | Leave the node NotReady until a CNI (Cilium) is installed.                                                                                                        |
| `kube_proxy_mode`           | `string`       | `"kube-proxy"` | No       | "none" when Cilium replaces kube-proxy.                                                                                                                           |
| `enable_audit`              | `bool`         | `false`        | No       | API server audit logging, all or nothing: mounts files/policy.yaml, adds audit-log-path and audit-policy-file, and mounts the policy and log volumes.             |
| `enable_dnsmasq`            | `bool`         | `false`        | No       | Run dnsmasq in the node so dnsmasq_domain and its subdomains resolve to the node's address. Installs the package with apt, so the node needs internet access.     |
| `dnsmasq_domain`            | `string`       | `"svc.local"`  | No       | Domain dnsmasq answers for, with all its subdomains.                                                                                                              |
| `mount_docker_socket`       | `bool`         | `false`        | No       | Mount the host's /var/run/docker.sock into the node. Pods that reach it control the host's Docker.                                                                |
| `service_node_port_range`   | `string`       | `null`         | No       | kube-apiserver --service-node-port-range, e.g. "1-32767". null keeps the default.                                                                                 |
| `network_label`             | `string`       | -              | Yes      | Docker label key set on the network this module creates. It tells a module-made network from one to reuse.                                                        |
| `create_network`            | `bool`         | `null`         | No       | null: create the "kind" Docker network unless an unmanaged one exists, then reuse it. true or false forces either. A reused network ignores subnet and subnet_v6. |
| `subnet`                    | `object`       | see code       | No       | CIDR and gateway of the Docker network the module creates.                                                                                                        |
| `subnet_v6`                 | `object`       | `null`         | No       | Also switches the cluster to dual-stack.                                                                                                                          |
| `port_mappings`             | `list(object)` | `[]`           | No       | Node ports published on the host. Leave empty if Traefik already holds 80/443.                                                                                    |
| `containerd_config_patches` | `list(string)` | `[]`           | No       | TOML patches merged into containerd's config, e.g. a registry mirror.                                                                                             |
| `extra_mounts`              | `list(object)` | `[]`           | No       | Host paths mounted into the control-plane node. A relative host_path resolves against the directory Terraform runs in, so pass absolute paths.                    |
| `kubeadm_config_patches`    | `list(string)` | `[]`           | No       | YAML kubeadm patches for the control-plane node, e.g. API audit flags. Mount what they reference with extra_mounts.                                               |
| `node_labels`               | `map(string)`  | `{}`           | No       | Labels set on the node.                                                                                                                                           |

## Outputs

| Name              | Description                                      |
| ----------------- | ------------------------------------------------ |
| `context_name`    | Kubeconfig context name, `kind-<name>`.          |
| `kubeconfig_path` | Path of the written kubeconfig.                  |
| `endpoint`        | URL of the Kubernetes API server.                |
| `network_gateway` | FRR's router id and the Cilium BGP peer address. |

## Resources Created

- `data.external.network` (data source)
- `data.docker_network.existing` (data source)
- `docker_network.this`
- `kind_cluster.this`
- `terraform_data.dnsmasq`

## Notes

- The module reuses an existing unmanaged `kind` Docker network when it finds one, and creates its own otherwise. `create_network` forces either choice. A reused network ignores `subnet` and `subnet_v6`, so `network_gateway` reports the existing gateway.
- `enable_dnsmasq` installs dnsmasq in the node with `apt`, so the node needs internet access when the cluster is created.
- `mount_docker_socket` lets any pod that reaches the socket control the host's Docker. Leave it off unless a workload needs it.
- `service_node_port_range` is opt-in. Kubernetes' default range is 30000-32767. Set a wider one, such as `1-32767`, when a gateway like Envoy Gateway has to publish low ports through NodePorts.
- Podman users should read the [Podman guide](../docs/podman.md) before running `kind` on a rootless machine.
