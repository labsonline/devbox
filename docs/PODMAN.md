# Podman

Host prerequisites for running the ephemeral stack ([FRR](FRR.md),
[BIND9](BIND.md), [kind](KIND.md)) under podman. On macOS the
containers run inside the podman machine VM, so kernel settings belong
there; on Linux they apply to the host itself. The persistent-path
services (Traefik, NetBird, OpenBao) run inside the sandbox VM under
docker instead — see [DOCKER.md](DOCKER.md). The full bring-up sequence
is in [RUNBOOK.md](RUNBOOK.md).

## Prerequisites

- Rootful podman — FRR and BIND use host networking and added
  capabilities: `podman machine set --rootful` on macOS, or rootful
  podman on Linux
- `envsubst` on the host for config rendering: `brew install gettext`
  (macOS) or the `gettext` package (Linux)
- IPv4/IPv6 forwarding (below) so the host routes between the bridges
  and BGP-learned LoadBalancer routes

### Linux

```sh
sudo tee /etc/sysctl.d/99-ephemeral.conf <<'SYSCTL'
net.ipv4.ip_forward=1
net.ipv6.conf.all.forwarding=1
net.ipv6.conf.default.forwarding=1
net.ipv6.conf.all.disable_ipv6=0
SYSCTL
sudo sysctl --system
```

### macOS

Create a rootful VM with enough headroom, then apply the sysctls inside
it:

```sh
podman machine init --cpus 4 --memory 8192 --rootful
podman machine start

podman machine ssh -- "printf 'net.ipv4.ip_forward=1\nnet.ipv6.conf.all.forwarding=1\nnet.ipv6.conf.default.forwarding=1\n' | sudo tee /etc/sysctl.d/99-ephemeral.conf && sudo sysctl --system"
```

Traffic from outside the Mac reaches the VM through gvproxy forwards
(DNS `53/udp+tcp` for Let's Encrypt validation against BIND; socket
path varies by podman version; `192.168.127.2` is the VM):

```sh
GVSOCK="$HOME/.local/share/containers/podman/machine/podman-machine-default-gvproxy.sock"
for f in '{"local":":53","remote":"192.168.127.2:53","protocol":"udp"}' \
         '{"local":":53","remote":"192.168.127.2:53","protocol":"tcp"}'; do
  curl -s --unix-socket "$GVSOCK" http://unix/services/forwarder/expose -X POST -d "$f"
done
```

> [!IMPORTANT]
> gvproxy forwards do not survive `podman machine stop` — re-run the
> block above after every VM restart.
