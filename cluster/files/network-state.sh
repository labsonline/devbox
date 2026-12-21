#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>
set -Eeuo pipefail

usage() {
  echo "usage: network-state.sh <network> <label-key> <label-value>"
  echo 'Terraform external data source: prints {"foreign":"true|false"}.'
  echo "foreign is true when the Docker network exists and was not created by this module."
}

err_file=""

main() {
  if [[ ${1:-} == "-h" || ${1:-} == "--help" ]]; then
    usage
    exit 0
  fi
  [[ $# -eq 3 ]] || {
    usage >&2; exit 2
  }

  local network="$1" key="$2" value="$3" label err
  err_file=$(mktemp)
  trap 'rm -f "${err_file}"' EXIT
  # stdout is the label and nothing else: a CLI warning on stderr must not change it.
  # Anything but "No such network" (daemon down, wrong context) must fail the plan, not read as absent.
  if ! label=$(docker network inspect --format "{{ index .Labels \"${key}\" }}" "${network}" 2>"${err_file}"); then
    err=$(<"${err_file}")
    # Older Docker says "No such network: x", newer "network x not found"; a bare "not found"
    # would also match a missing context or docker binary, which must fail the plan.
    if [[ ${err} == *"No such network"* || ${err} == *"network ${network} not found"* ]]; then
      echo '{"foreign":"false"}'
      return 0
    fi
    echo "error: docker network inspect ${network}: ${err}" >&2
    exit 1
  fi

  if [[ ${label} == "${value}" ]]; then
    echo '{"foreign":"false"}'
  else
    echo '{"foreign":"true"}'
  fi
}

main "$@"
