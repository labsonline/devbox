# Podman

Use [Podman](https://podman.io/) as the Docker-compatible engine for the `docker` container backend and for the `kind` cluster. The Terraform modules talk to the Docker API, and Podman serves a compatible API on its socket, so no module change is needed. On macOS the containers run inside the Podman machine VM, so kernel settings belong there. On Linux they apply to the host.

> [!NOTE]
> This guide was not run in this repository's test environment. It follows the upstream [Podman documentation](https://docs.podman.io/), so check it against your Podman version.

## Prerequisites

- Rootful Podman. FRR runs on the host network with added capabilities, and BIND publishes port 53: `podman machine set --rootful` on macOS, or rootful Podman on Linux.
- IPv4 and IPv6 forwarding, so the host routes between the bridges and the routes that BGP learns.
- `net.ipv4.ip_unprivileged_port_start=53`, because BIND runs as a non-root user even in rootful Podman. It lets every unprivileged user bind ports 53 and up.

### Linux

```bash
sudo tee /etc/sysctl.d/99-sandbox.conf <<'SYSCTL'
net.ipv4.ip_forward=1
net.ipv6.conf.all.forwarding=1
net.ipv6.conf.default.forwarding=1
net.ipv6.conf.all.disable_ipv6=0
net.ipv4.ip_unprivileged_port_start=53
SYSCTL
sudo sysctl --system
```

### macOS

Create a rootful VM with enough headroom, then apply the sysctls inside it:

```bash
podman machine init --cpus 4 --memory 8192 --rootful
podman machine start

podman machine ssh -- "printf 'net.ipv4.ip_forward=1\nnet.ipv6.conf.all.forwarding=1\nnet.ipv6.conf.default.forwarding=1\nnet.ipv4.ip_unprivileged_port_start=53\n' | sudo tee /etc/sysctl.d/99-sandbox.conf && sudo sysctl --system"
```

Traffic from outside the Mac reaches the VM through gvproxy forwards. Forward DNS (`53/udp` and `53/tcp`) when Let's Encrypt validates against BIND. Bind the forward to one address of the Mac, such as `192.0.2.10:53`, because `:53` listens on every interface and exposes the name server to the whole network. The socket path varies by Podman version, and `192.168.127.2` is the VM:

```bash
GVSOCK="$HOME/.local/share/containers/podman/machine/podman-machine-default-gvproxy.sock"
for f in '{"local":"192.0.2.10:53","remote":"192.168.127.2:53","protocol":"udp"}' \
         '{"local":"192.0.2.10:53","remote":"192.168.127.2:53","protocol":"tcp"}'; do
  curl -s --unix-socket "$GVSOCK" http://unix/services/forwarder/expose -X POST -d "$f"
done
```

> [!IMPORTANT]
> The gvproxy forwards do not survive `podman machine stop`. Run the block again after every VM restart.

## Point Terraform and kind at Podman

Export the Podman API socket as the Docker host before you run Terraform. The Docker provider and the `kind` provider both honour it:

```bash
export DOCKER_HOST="unix://$(podman machine inspect --format '{{.ConnectionInfo.PodmanSocket.Path}}')"
docker version   # optional check; the Podman API answers as a Docker engine
```

On Linux with rootful Podman, enable the system socket (`sudo systemctl enable --now podman.socket`) and use `DOCKER_HOST=unix:///run/podman/podman.sock`.

Set `docker_gid` on the Traefik module to the group of the socket inside the VM. It is usually `0` for a rootful machine.

## aardvark-dns and BIND on port 53

BIND listens on every interface, so it claims port 53 on the gateway address of each bridge network as the networks appear. Podman's per-network resolver, aardvark-dns, wants the same `<gateway>:53`, and containers on those networks then fail to start with:

```text
Error starting server failed to bind udp listener on 172.30.0.1:53: IO error: Address already in use (os error 98)
```

Move aardvark-dns to another port. netavark installs firewall redirects, so containers still query `<gateway>:53` transparently, container name resolution keeps working, and BIND keeps port 53. On macOS the setting belongs inside the machine VM. On Linux, put it in `/etc/containers/containers.conf.d/` on the host:

```bash
sudo mkdir -p /etc/containers/containers.conf.d
printf '[network]\ndns_bind_port = 10053\n' | sudo tee /etc/containers/containers.conf.d/50-dns-bind-port.conf
```

On macOS, run the same inside the machine:

```bash
podman machine ssh -- 'sudo mkdir -p /etc/containers/containers.conf.d && printf "[network]\ndns_bind_port = 10053\n" | sudo tee /etc/containers/containers.conf.d/50-dns-bind-port.conf'
```

The long-running Podman API service reads `containers.conf` only at startup. Restart it, then recreate any network that failed. On Linux:

```bash
sudo systemctl restart podman.service podman.socket
```

On macOS:

```bash
podman machine ssh -- sudo systemctl restart podman.service podman.socket
```
