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

# Script-level so the EXIT trap still sees it after main returns.
work=""

cleanup() {
  [[ -z ${work} ]] || rm -rf "${work}"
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

  # The ISO holds the same secrets as user-data, so it is private to the owner.
  umask 077

  local -a files=()
  local f
  for f in user-data meta-data network-config; do
    [[ -f "${SEED_DIR}/${f}" ]] && files+=("${SEED_DIR}/${f}")
  done
  mkdir -p "$(dirname "${SEED_ISO}")"

  # Build next to the target and move it into place on success, so a failed
  # build leaves the previous ISO alone.
  work="$(mktemp -d "$(dirname "${SEED_ISO}")/.seed-iso.XXXXXX")"
  trap cleanup EXIT
  local out="${work}/seed.iso"

  if command -v xorriso >/dev/null; then
    xorriso -as mkisofs -output "${out}" -volid cidata -joliet -rock "${files[@]}"
  elif command -v mkisofs >/dev/null || command -v genisoimage >/dev/null; then
    "$(command -v mkisofs || command -v genisoimage)" \
      -output "${out}" -volid cidata -joliet -rock "${files[@]}"
  elif command -v hdiutil >/dev/null; then
    mkdir "${work}/stage"
    cp "${files[@]}" "${work}/stage/"
    hdiutil makehybrid -iso -joliet -default-volume-name cidata -o "${out}" "${work}/stage" >/dev/null
    [[ -f ${out} ]] || mv "${out}.iso" "${out}"
  else
    echo "no ISO tool found" >&2
    exit 1
  fi

  chmod 0600 "${out}"
  mv -f "${out}" "${SEED_ISO}"
}

main "$@"
