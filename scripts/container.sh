#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>
set -Eeuo pipefail

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  echo "usage: container.sh"
  echo "Run inside the cluster node: opens the NodePort range 1-32767 on kube-apiserver."
  exit 0
fi

IPv4_ADDR=$(ip -br addr show eth0 | awk '{ print $3 }' | cut -d / -f 1)

# add flag (not present by default): --service-node-port-range=1-32767
# wait for kubeadm to generate the static pod manifest before patching it
MANIFEST=/etc/kubernetes/manifests/kube-apiserver.yaml
until [[ -f "${MANIFEST}" ]]; do sleep 1; done
grep -q -- --service-node-port-range "${MANIFEST}" ||
  sed -i "s/--advertise-address=${IPv4_ADDR}/&\n    - --service-node-port-range=1-32767/" "${MANIFEST}"
