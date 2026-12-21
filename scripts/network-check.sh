#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>
#
# Terraform external data source: says whether this module should own the network.
# It should when the network is missing, or carries the label the module sets (value "managed").
set -Eeuo pipefail

if [[ ${1:-} == "-h" || ${1:-} == "--help" ]]; then
  echo "usage: network-check.sh NETWORK LABEL [docker|apple]"
  exit 0
fi

create=true
backend=${3:-docker}
# A separate assignment, so an unreachable daemon fails instead of "missing".
if [[ ${backend} == apple ]]; then
  list=$(container network ls --format json | LABEL="$2" yq -p json '.[] | (.configuration.name // .id) + " " + (.configuration.labels[strenv(LABEL)] // "")')
else
  list=$(docker network ls --format "{{.Name}} {{.Label \"$2\"}}")
fi
while read -r name owner; do
  # Ours only when the label carries the value the module sets: anything else is a foreign network.
  [[ ${name} == "$1" && ${owner} != managed ]] && create=false
done <<<"${list}"
printf '{"create":"%s"}\n' "${create}"
