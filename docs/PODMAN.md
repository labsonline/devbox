# Podman

Host prerequisites for running the ephemeral stack ([FRR](FRR.md),
[BIND9](BIND.md), [kind](KIND.md)) under podman. On macOS the
containers run inside the podman machine VM, so kernel settings belong
there; on Linux they apply to the host itself. The persistent-path
services (Traefik, NetBird, Cosmian KMS) run inside the sandbox VM under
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
- `dns_bind_port` moved off 53 (below) so aardvark-dns can coexist with
  BIND's host-mode listener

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

## NetBird client inside the machine VM

To enroll the machine VM as a NetBird peer (so it can reach the
LoadBalancer networks over the mesh), install the client binary and
run it as a systemd service inside the VM:

```sh
podman machine ssh
# inside the VM, as root:
curl -fsSL -o /var/usrlocal/bin/netbird \
  https://github.com/netbirdio/netbird/releases/latest/download/netbird_linux_arm64  # match VM arch
chown root:root /var/usrlocal/bin/netbird && chmod 755 /var/usrlocal/bin/netbird
restorecon -v /var/usrlocal/bin/netbird
mkdir -p /var/log/netbird
netbird service install && netbird service start
netbird up --management-url https://vpn.sandbox.testplay.io --setup-key <key>
netbird status   # Management: Connected
```

> [!IMPORTANT]
> The `restorecon` is not optional. Fedora CoreOS runs SELinux
> enforcing, and a binary copied into `/var/usrlocal/bin` (what
> `/usr/local` resolves to) keeps the label of wherever it was staged
> (e.g. `admin_home_t` from `/root`). It runs fine from a root shell,
> but systemd refuses to exec it — the service loops with
> `status=203/EXEC` / `Permission denied` while
> `dial unix /var/run/netbird.sock: no such file or directory` piles up
> on the client side. `restorecon` resets the label to the policy
> default (`bin_t`); re-run it after every binary upgrade.

The VM is disposable: `podman machine rm` wipes the binary, the unit,
and the peer identity in `/var/lib/netbird/`, so a recreated VM must
repeat the steps above with a fresh setup key (and remove the stale
peer in the dashboard).

## aardvark-dns vs. BIND on port 53

BIND runs in host network mode with `listen-on { any; }`, so it claims
port 53 on every interface — including the gateway IPs of bridge
networks as they appear. aardvark-dns (podman's per-network resolver)
also wants `<gateway>:53`, so bridge-network containers fail to start
with:

```text
Error starting server failed to bind udp listener on 172.30.0.1:53: IO error: Address already in use (os error 98)
```

Fix: move aardvark-dns to another port. netavark installs firewall
redirect rules so containers still query `<gateway>:53` transparently;
container name resolution is unaffected and BIND keeps port 53 on the
host. On macOS the setting belongs inside the machine VM; on Linux, in
`/etc/containers/containers.conf.d/` on the host:

```sh
podman machine ssh -- 'sudo mkdir -p /etc/containers/containers.conf.d && printf "[network]\ndns_bind_port = 10053\n" | sudo tee /etc/containers/containers.conf.d/50-dns-bind-port.conf'
```

The long-running podman API service only reads `containers.conf` at
startup, so restart it, then recreate any networks that failed:

```sh
podman machine ssh -- sudo systemctl restart podman.service podman.socket
```
