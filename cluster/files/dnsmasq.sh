#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>
set -Eeuo pipefail

if [[ ${1:-} == "-h" || ${1:-} == "--help" ]]; then
  echo "usage: [DOMAIN_NAME=svc.local] [IFACE=eth0] [UPSTREAM_DNS=ip] dnsmasq.sh"
  echo "Run inside the cluster node: resolves DOMAIN_NAME and its subdomains to the node."
  exit 0
fi

DOMAIN_NAME="${DOMAIN_NAME:-svc.local}"
IFACE="${IFACE:-eth0}"
UPSTREAM_DNS="${UPSTREAM_DNS:-}"

# Wait for a global IPv4 on the interface (DHCP may still be in progress).
IPv4_ADDR=""
for _ in $(seq 1 30); do
  IPv4_ADDR=$(ip -4 -o addr show dev "${IFACE}" scope global | awk '{ split($4, a, "/"); print a[1]; exit }')
  [[ -n ${IPv4_ADDR} ]] && break
  sleep 1
done
[[ -n ${IPv4_ADDR} ]] || {
  echo "error: no IPv4 address on ${IFACE}" >&2; exit 1
}

# Fail early, before touching any config, if another DNS server already owns an address dnsmasq binds (the node
# address and loopback), over UDP or TCP: dnsmasq cannot share it. A wildcard listener also blocks a per-address bind.
# ss prints: Netid State Recv-Q Send-Q Local Peer Process.
holder=$(ss -H -lntup 'sport = :53' | awk -v node="${IPv4_ADDR}:53" '($5 == node || $5 == "127.0.0.1:53" || $5 == "*:53" || $5 == "0.0.0.0:53") && $7 !~ /dnsmasq/ { print $7; exit }')
[[ -z ${holder} ]] || {
  echo "error: port 53 on ${IPv4_ADDR} or 127.0.0.1 is already used by ${holder}; free it or leave enable_dnsmasq off" >&2; exit 1
}

# Upstream: the IPv4 DNS server resolved learned on this link (e.g. via DHCP), unless overridden.
if systemctl is-active --quiet systemd-resolved; then
  UPSTREAM_DNS=${UPSTREAM_DNS:-$(resolvectl dns "${IFACE}" | tr ' ' '\n' | grep -E '^[0-9]+(\.[0-9]+){3}$' | head -n1 || true)}
else
  UPSTREAM_DNS=${UPSTREAM_DNS:-$(awk '/^nameserver/ { print $2; exit }' /etc/resolv.conf)}
fi
[[ -n ${UPSTREAM_DNS} ]] || {
  echo "error: no upstream DNS for ${IFACE}; set UPSTREAM_DNS" >&2; exit 1
}

# Set KEY=VALUE in /etc/default/dnsmasq, uncommenting or appending as needed.
set_default() {
  local key="$1" value="$2" file=/etc/default/dnsmasq
  if grep -qE "^#?[[:space:]]*${key}=" "${file}"; then
    sed -i -E "s|^#?[[:space:]]*${key}=.*|${key}=${value}|" "${file}"
  else
    echo "${key}=${value}" >>"${file}"
  fi
}

# Don't depend on the resolvconf hook (absent with systemd-resolved).
set_default IGNORE_RESOLVCONF yes
set_default DNSMASQ_EXCEPT '"lo"'

# Bind per-address (never the 0.0.0.0:53 wildcard) so dnsmasq coexists with resolved's 127.0.0.53 stub.
cat >/etc/dnsmasq.d/00-base.conf <<EOF
bind-dynamic
listen-address=127.0.0.1
listen-address=${IPv4_ADDR}
no-resolv
server=${UPSTREAM_DNS}
EOF

# Wildcard record: ${DOMAIN_NAME} and all subdomains resolve to this node.
echo "address=/${DOMAIN_NAME}/${IPv4_ADDR}" >/etc/dnsmasq.d/svc.conf

# /etc/hosts overrides address= for exact names; map the hostname to the real IP, not 127.0.1.1.
# Rewrite in place: container runtimes bind-mount /etc/hosts, and sed -i cannot rename over a mount.
hosts=$(sed -E "s/^127\.0\.1\.1([[:space:]])/${IPv4_ADDR}\1/" /etc/hosts)
printf '%s\n' "${hosts}" >/etc/hosts

dnsmasq --test
systemctl enable dnsmasq

# A failed start only says "see journalctl"; print why, plus what already holds port 53, so the caller's log shows it.
if ! systemctl restart dnsmasq; then
  {
    echo "error: dnsmasq failed to start; last journal lines:"
    journalctl -u dnsmasq --no-pager -n 15 || true
    echo "port 53 listeners:"
    ss -lntup 'sport = :53' || true
  } >&2
  exit 1
fi
# Host processes (k0s resolves api.externalAddress) use the system resolver, not dnsmasq: route the domain to it.
# A "~" routing domain sends only DOMAIN_NAME and its subdomains to dnsmasq; everything else keeps its normal path.
if systemctl is-active --quiet systemd-resolved; then
  install -d /etc/systemd/resolved.conf.d
  cat >/etc/systemd/resolved.conf.d/10-dnsmasq.conf <<EOF
[Resolve]
DNS=127.0.0.1
Domains=~${DOMAIN_NAME}
EOF
fi
# Restart resolved afterwards so it re-enables the stub it turned off earlier and loads the routing domain.
systemctl is-active --quiet systemd-resolved && systemctl restart systemd-resolved

# What the host itself resolves (k0s, kubelet) must match, not only what dnsmasq answers. Only
# systemd-resolved is pointed at dnsmasq above, so any other resolver setup is not checked.
if systemctl is-active --quiet systemd-resolved; then
  host_got=$(getent ahostsv4 "${DOMAIN_NAME}" | awk '{ print $1; exit }')
  [[ ${host_got} == "${IPv4_ADDR}" ]] || {
    echo "error: host resolver gives ${DOMAIN_NAME} -> '${host_got}', expected ${IPv4_ADDR}" >&2; exit 1
  }
fi

# Verify: ask dnsmasq itself when dig exists, otherwise at least check that it listens.
if command -v dig >/dev/null; then
  got=$(dig +short @"${IPv4_ADDR}" "${DOMAIN_NAME}")
  [[ ${got} == "${IPv4_ADDR}" ]] || {
    echo "error: ${DOMAIN_NAME} -> '${got}', expected ${IPv4_ADDR}" >&2; exit 1
  }
else
  # The listener check above already ran; only the answer itself is unchecked.
  echo "warning: dig is not installed, so dnsmasq's own answer for ${DOMAIN_NAME} was not checked" >&2
fi
