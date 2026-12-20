#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>
#
# Build a NoCloud seed (volume label "cidata") from SEED_DIR into SEED_FILE.
# SEED_FORMAT is "iso" (ISO 9660 for a CD or virtual media) or "img" (a 1.44 MB FAT12
# floppy image for a BMC's virtual floppy).
set -Eeuo pipefail

# Size of a 3.5 inch floppy, the largest image a BMC virtual floppy takes.
readonly floppy_kib=1440

usage() {
  echo "usage: SEED_DIR=<dir> SEED_FILE=<file> SEED_FORMAT=iso|img ${0##*/}" >&2
  echo "iso needs one of: xorriso, mkisofs, genisoimage, hdiutil." >&2
  echo "img needs mformat and mcopy (mtools), or hdiutil on macOS." >&2
}

# Script-level so the EXIT trap still sees them after main returns.
work=""
mounted=""

cleanup() {
  if [[ -n ${mounted} ]]; then
    hdiutil detach "${mounted}" >/dev/null 2>&1 || hdiutil detach -force "${mounted}" >/dev/null 2>&1 || true
  fi
  [[ -z ${work} ]] || rm -rf "${work}"
}

build_iso() {
  local out="$1"
  shift
  if command -v xorriso >/dev/null; then
    xorriso -as mkisofs -output "${out}" -volid cidata -joliet -rock "$@"
  elif command -v mkisofs >/dev/null || command -v genisoimage >/dev/null; then
    "$(command -v mkisofs || command -v genisoimage)" \
      -output "${out}" -volid cidata -joliet -rock "$@"
  elif command -v hdiutil >/dev/null; then
    mkdir "${work}/stage"
    cp "$@" "${work}/stage/"
    hdiutil makehybrid -iso -joliet -default-volume-name cidata -o "${out}" "${work}/stage" >/dev/null
    [[ -f ${out} ]] || mv "${out}.iso" "${out}"
  else
    echo "no ISO tool found (xorriso, mkisofs, genisoimage or hdiutil)" >&2
    exit 1
  fi
}

build_img() {
  local out="$1"
  shift
  if command -v mformat >/dev/null && command -v mcopy >/dev/null; then
    # -C creates the image file, -f 1440 makes it a 1.44 MB floppy, and mtools upper-cases the label.
    mformat -C -f "${floppy_kib}" -v cidata -i "${out}" ::
    mcopy -i "${out}" "$@" :: || {
      echo "the seed files do not fit on a ${floppy_kib} KiB floppy" >&2
      exit 1
    }
  elif command -v hdiutil >/dev/null; then
    # A raw FAT12 image, no partition table, the layout a floppy has.
    hdiutil create -size "${floppy_kib}k" -fs MS-DOS -volname CIDATA -layout NONE -ov -o "${work}/floppy" >/dev/null
    mv "${work}/floppy.dmg" "${out}"
    mounted="${work}/mnt"
    mkdir "${mounted}"
    hdiutil attach -nobrowse -mountpoint "${mounted}" "${out}" >/dev/null
    cp "$@" "${mounted}/" || {
      echo "the seed files do not fit on a ${floppy_kib} KiB floppy" >&2
      exit 1
    }
    hdiutil detach "${mounted}" >/dev/null
    mounted=""
  else
    echo "no floppy image tool found (mformat and mcopy from mtools, or hdiutil)" >&2
    exit 1
  fi
}

main() {
  if [[ ${1:-} == "-h" || ${1:-} == "--help" ]]; then
    usage
    exit 0
  fi
  [[ -n ${SEED_DIR:-} && -n ${SEED_FILE:-} ]] || {
    usage
    exit 2
  }
  case "${SEED_FORMAT:-}" in
  iso | img) ;;
  *)
    echo "SEED_FORMAT must be iso or img" >&2
    usage
    exit 2
    ;;
  esac

  # The seed holds the same secrets as user-data, so it is private to the owner.
  umask 077

  local -a files=()
  local f
  for f in user-data meta-data network-config; do
    [[ -f "${SEED_DIR}/${f}" ]] && files+=("${SEED_DIR}/${f}")
  done
  mkdir -p "$(dirname "${SEED_FILE}")"

  # Build next to the target and move it into place on success, so a failed
  # build leaves the previous seed alone.
  work="$(mktemp -d "$(dirname "${SEED_FILE}")/.seed-build.XXXXXX")"
  trap cleanup EXIT
  local out="${work}/seed.${SEED_FORMAT}"

  "build_${SEED_FORMAT}" "${out}" "${files[@]}"

  chmod 0600 "${out}"
  mv -f "${out}" "${SEED_FILE}"
}

main "$@"
