# Apple Container

## Prerequisites

- Apple [`container`](https://github.com/apple/container) with its
  services started (`container system start`)
- The `k8s` plugin, which provides `container k8s`; without it the command
  reports `unknown command 'k8s'`

## Create a local Kubernetes cluster on macOS with container

Set the domain that the cluster node resolves for its services:

```sh
export DOMAIN_NAME=${DOMAIN_NAME:-svc.local}
```

Create the cluster, install the packages, then configure the node, running
from the repository root:

```sh
# create the cluster
container k8s create --rm --name kubernetes -c 4 -m 16G

# add packages
container exec -it kubernetes apt update
container exec -it kubernetes apt install -y vim dnsmasq

# resolve ${DOMAIN_NAME} and its subdomains to the node
container cp scripts/dnsmasq.sh kubernetes:/usr/local/bin/dnsmasq.sh
container exec -it -e DOMAIN_NAME="${DOMAIN_NAME}" kubernetes bash /usr/local/bin/dnsmasq.sh

# open the full NodePort range on kube-apiserver
container cp scripts/container.sh kubernetes:/usr/local/bin/container.sh
container exec -it kubernetes bash /usr/local/bin/container.sh
```

TODO: a custom node image that bakes in these steps. No Dockerfile for it
exists in this repository yet.

## Configure DNS resolver on macOS

```sh
IPv4_ADDR=$(container exec kubernetes ip -br addr sh eth0 | awk '{ print $3 }' | cut -d / -f 1)

# configure resolver
sudo tee /etc/resolver/${DOMAIN_NAME} <<EOF
domain ${DOMAIN_NAME}
search ${DOMAIN_NAME}
nameserver ${IPv4_ADDR}
EOF
```
