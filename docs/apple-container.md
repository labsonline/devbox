# Apple container

Run the sandbox on macOS with Apple's [`container`](https://github.com/apple/container) CLI instead of Docker. It covers two things: the Kubernetes cluster (`distribution = "apple"` in the [cluster module](../cluster/README.md)) and the infra services (`container_backend = "apple"` in the service modules).

## Prerequisites

- macOS 26 or later on Apple silicon.
- Apple `container` 1.7 or later, with its services started: `container system start`.
- `uv`, because the Terraform modules call `scripts/container-driver.py` through it.
- `kubectl`, to talk to the cluster.

## Create the cluster

Select the engine in the cluster module. The `apple` object sizes the nodes:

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
    workers = [{ count = 1 }]
  }

  disable_default_cni     = true
  service_node_port_range = "1-32767"
  enable_dnsmasq          = true
  dnsmasq_domain          = "sandbox.example.com"
}
```

Terraform creates the cluster with `container cluster create`, writes the kubeconfig to `kubeconfig_path` with mode 0600, and then patches the control-plane node: the NodePort range, optional audit logging, node labels, and dnsmasq. Your `~/.kube/config` is not touched. Use the file explicitly:

```bash
export KUBECONFIG="$PWD/kubeconfig.yaml"
kubectl get nodes
```

Changing the node count or size replaces the cluster, because the nodes are VMs. `service_node_port_range` is opt-in: set it only when something, such as Envoy Gateway, needs NodePorts below 30000.

## Resolve the cluster domain on macOS

dnsmasq in the node answers for `dnsmasq_domain` and every subdomain, with the node's address. Tell macOS to ask the node for that domain:

```bash
DOMAIN_NAME=sandbox.example.com
NODE_ADDR=$(container exec sandbox ip -br addr sh enp0s1 | awk '{ print $3 }' | cut -d / -f 1)

sudo mkdir -p /etc/resolver
sudo tee "/etc/resolver/${DOMAIN_NAME}" <<EOF
domain ${DOMAIN_NAME}
search ${DOMAIN_NAME}
nameserver ${NODE_ADDR}
EOF
```

The control-plane node is named like the cluster (`sandbox` above), and `enp0s1` is the interface of the node image at the time of writing. Check it with `container exec sandbox ip -br addr` when the command prints nothing.

## Run the services on the Apple backend

Set `container_backend = "apple"` on Cosmian, BIND, NetBird, FRR and Traefik. Apple's `container` differs from Docker in ways the modules handle or report:

| Docker feature                                         | Apple backend                                              |
| ------------------------------------------------------ | ---------------------------------------------------------- |
| Host networking (`network_mode = "host"`)              | Not available: FRR peers from its own address              |
| Docker socket mount, container discovery by labels     | Not available: Traefik reads routes from its file provider |
| `restart`, `sysctls`, `no-new-privileges`, log options | Dropped, and listed in the module's `unsupported` output   |
| Fixed container addresses                              | Dropped                                                    |
| Host ports below 1024                                  | Need root                                                  |

The [container README](../container/README.md) lists the full set. The driver writes its log to `${TMPDIR}/container-driver.log`; set `CONTAINER_DRIVER_KEEP=1` to keep a failed container, or the partial cluster of a failed create, when you debug a failed action. Everything the driver drops is listed in the `unsupported` output of the [`container/run`](../container/README.md) module.

> [!NOTE]
> The Apple backend and cluster were exercised against `container` 1.7.1. Other versions are untested.
