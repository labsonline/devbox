#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>
#
# Build a NoCloud seed ISO (volume label "cidata") from SEED_DIR into SEED_ISO.
set -Eeuo pipefail

usage() {
  echo "usage: SEED_DIR=<dir> SEED_ISO=<file> ${0##*/}" >&2
  echo "Needs one of: xorriso, mkisofs, genisoimage, hdiutil." >&2
}

main() {
  if [[ ${1:-} == "-h" || ${1:-} == "--help" ]]; then
    usage
    exit 0
  fi
  [[ -n ${SEED_DIR:-} && -n ${SEED_ISO:-} ]] || {
    usage
    exit 2
  }

  local -a files=()
  local f
  for f in user-data meta-data network-config; do
    [[ -f "${SEED_DIR}/${f}" ]] && files+=("${SEED_DIR}/${f}")
  done
  mkdir -p "$(dirname "${SEED_ISO}")"
  rm -f "${SEED_ISO}"

  if command -v xorriso >/dev/null; then
    xorriso -as mkisofs -output "${SEED_ISO}" -volid cidata -joliet -rock "${files[@]}"
  elif command -v mkisofs >/dev/null || command -v genisoimage >/dev/null; then
    "$(command -v mkisofs || command -v genisoimage)" \
      -output "${SEED_ISO}" -volid cidata -joliet -rock "${files[@]}"
  elif command -v hdiutil >/dev/null; then
    local stage
    stage="$(mktemp -d)"
    trap 'rm -rf "${stage}"' EXIT
    cp "${files[@]}" "${stage}/"
    hdiutil makehybrid -iso -joliet -default-volume-name cidata -o "${SEED_ISO}" "${stage}" >/dev/null
    [[ -f ${SEED_ISO} ]] || mv "${SEED_ISO}.iso" "${SEED_ISO}"
  else
    echo "no ISO tool found" >&2
    exit 1
  fi
}

main "$@"
