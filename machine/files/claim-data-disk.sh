#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>
#
# Claim a blank disk as the openebs-vg volume group on the first boot of a
# cloud-init host. It never wipes: cloud-init runs it again whenever the seed
# changes, and the disk may hold data by then.
set -Eeuo pipefail

readonly vg=openebs-vg

usage() {
  echo "usage: ${0##*/} <device>" >&2
  echo "Creates the ${vg} volume group on a blank <device>; does nothing if ${vg} exists." >&2
}

die() {
  echo "${0##*/}: $*" >&2
  exit 1
}

main() {
  if [[ ${1:-} == "-h" || ${1:-} == "--help" ]]; then
    usage
    exit 0
  fi
  [[ $# -eq 1 && -n $1 ]] || {
    usage
    exit 2
  }
  local disk="$1" signatures devices

  if vgs "${vg}" >/dev/null 2>&1; then
    echo "volume group ${vg} exists, leaving ${disk} alone"
    return 0
  fi

  # Declared apart from the assignments, so a failing probe stops the script
  # instead of looking like a blank disk.
  signatures="$(wipefs --no-act "${disk}")"
  [[ -z ${signatures} ]] || die "${disk} already holds a filesystem, partition table or volume; not touching it"
  # One line for the device itself, one more for each partition or mapping on it.
  devices="$(lsblk --noheadings --output NAME "${disk}")"
  [[ -n ${devices} && ${devices} != *$'\n'* ]] || die "${disk} has partitions or mappings; not touching it"

  pvcreate "${disk}"
  vgcreate "${vg}" "${disk}"
}

main "$@"
