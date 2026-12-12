# Apple Container

## Create a local Kubernetes cluster on macOS with container

```sh
DOMAIN_NAME=${DOMAIN_NAME:-svc.local}
```

Choose one of the two approaches below to create the cluster.

### Using a custom container image

Bake package install, dnsmasq config, and the `kube-apiserver` node-port-range
patch into the node image instead of running them by hand after cluster
creation. Package install happens at build time; dnsmasq config and the
manifest patch happen at container boot via a `configure-node.service`
systemd oneshot unit, since the node's IP and the apiserver manifest don't
exist yet when the image is built.

```sh
# build the image
container build --build-arg DOMAIN_NAME="${DOMAIN_NAME}" -t local/kindest-node:dev -f hack/Dockerfile hack/

# create the cluster using it
container k8s create --rm --name kubernetes -c 4 -m 16G --node-image local/kindest-node:dev
```

### Using the default image

```sh
# create kind cluster
container k8s create --rm --name kubernetes -c 4 -m 16G

# add packages
container exec -it kubernetes apt update
container exec -it kubernetes apt install -y vim dnsmasq

# copy and run the same configuration script the custom image bakes in:
# enables dnsmasq, writes the DOMAIN_NAME record, and patches the
# kube-apiserver manifest with --service-node-port-range once kubeadm
# generates it
container cp ~/WorkSpace/modules/toolchain/scripts/configure-apple-container.sh kubernetes:/usr/local/bin/configure.sh
container exec -it -e DOMAIN_NAME="${DOMAIN_NAME}" kubernetes bash /usr/local/bin/configure.sh
```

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
