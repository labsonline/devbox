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
systemctl restart dnsmasq
# Restart resolved afterwards so it re-enables the stub it turned off earlier.
systemctl is-active --quiet systemd-resolved && systemctl restart systemd-resolved

# Verify: ask dnsmasq itself when dig exists, otherwise at least check that it listens.
if command -v dig >/dev/null; then
  got=$(dig +short @"${IPv4_ADDR}" "${DOMAIN_NAME}")
  [[ ${got} == "${IPv4_ADDR}" ]] || {
    echo "error: ${DOMAIN_NAME} -> '${got}', expected ${IPv4_ADDR}" >&2; exit 1
  }
else
  echo "warning: dig is not installed, so the answer for ${DOMAIN_NAME} was not checked" >&2
  for _ in $(seq 1 10); do
    ss -lun 2>/dev/null | grep -q "${IPv4_ADDR}:53 " && exit 0
    sleep 1
  done
  echo "error: dnsmasq is not listening on ${IPv4_ADDR}:53" >&2
  exit 1
fi
