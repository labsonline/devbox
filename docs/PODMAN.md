# Podman

Host prerequisites for running the ephemeral stack ([FRR](FRR.md),
[BIND9](BIND.md), [wg-easy](WIREGUARD.md)) under podman. On macOS the
containers run inside the podman machine VM, so kernel settings belong
there; on Linux they apply to the host itself. The full bring-up
sequence is in [RUNBOOK.md](RUNBOOK.md).

## Prerequisites

- Rootful podman — FRR and BIND use host networking and added
  capabilities: `podman machine set --rootful` on macOS, or rootful
  podman on Linux
- `envsubst` on the host for config rendering: `brew install gettext`
  (macOS) or the `gettext` package (Linux)
- Kernel settings below: IPv4/IPv6 forwarding so the host routes between
  wg clients, the bridges, and BGP-learned LoadBalancer routes;
  `src_valid_mark` for WireGuard's fwmark-based routing; and the
  `wireguard`/`ip6_tables`/`ip6table_nat` modules for dual-stack tunnels
  and NAT

### Linux

```sh
sudo tee /etc/sysctl.d/99-ephemeral.conf <<'SYSCTL'
net.ipv4.ip_forward=1
net.ipv4.conf.all.src_valid_mark=1
net.ipv6.conf.all.forwarding=1
net.ipv6.conf.default.forwarding=1
net.ipv6.conf.all.disable_ipv6=0
SYSCTL
sudo sysctl --system
sudo tee /etc/modules-load.d/wg-easy.conf <<'MOD'
wireguard
ip6_tables
ip6table_nat
MOD
sudo systemctl restart systemd-modules-load
```

### macOS

Create a rootful VM with enough headroom, then apply the sysctls and
modules inside it:

```sh
podman machine init --cpus 4 --memory 8192 --rootful
podman machine start

podman machine ssh -- "printf 'net.ipv4.ip_forward=1\nnet.ipv6.conf.all.forwarding=1\nnet.ipv6.conf.default.forwarding=1\nnet.ipv4.conf.all.src_valid_mark=1\n' | sudo tee /etc/sysctl.d/99-ephemeral.conf && sudo sysctl --system"
podman machine ssh -- "printf 'wireguard\nip6_tables\nip6table_nat\n' | sudo tee /etc/modules-load.d/ephemeral.conf && sudo systemctl restart systemd-modules-load"
```

Traffic from outside the Mac reaches the VM through gvproxy forwards
(WireGuard `51820/udp`, DNS `53/udp+tcp`; socket path varies by podman
version; `192.168.127.2` is the VM):

```sh
GVSOCK="$HOME/.local/share/containers/podman/machine/podman-machine-default-gvproxy.sock"
for f in '{"local":":51820","remote":"192.168.127.2:51820","protocol":"udp"}' \
         '{"local":":53","remote":"192.168.127.2:53","protocol":"udp"}' \
         '{"local":":53","remote":"192.168.127.2:53","protocol":"tcp"}'; do
  curl -s --unix-socket "$GVSOCK" http://unix/services/forwarder/expose -X POST -d "$f"
done
```

> [!IMPORTANT]
> gvproxy forwards do not survive `podman machine stop` — re-run the
> block above after every VM restart.
