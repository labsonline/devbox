#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>
#
# Keep NetBird's store encryption key wrapped by a NetHSM AES key.
#   init  One-shot, with the administrator: create the AES key on the NetHSM if it is
#         missing, then, if the data volume has no wrapped key yet, wrap one (the one in
#         NETBIRD_STORE_KEY, else a random one) and keep only the ciphertext there.
#   run   With the operator only: decrypt the key, render the configuration into a tmpfs
#         and start the server. The plaintext key never touches a disk.
# Usernames and passphrases must not contain control characters, quotes or backslashes:
# they are written to a curl config file.
set -Eeuo pipefail

readonly wrapped=/var/lib/netbird/store.key.enc
readonly template=/etc/netbird/config.yaml.tmpl
readonly rendered=/run/netbird/config.yaml
readonly ca=/etc/netbird/nethsm-ca.pem

usage() {
  echo "usage: netbird-start init|run"
  echo "Needs NETHSM_URL (host:port), NETHSM_KEY_ID, NETHSM_OPERATOR_USERNAME and"
  echo "NETHSM_OPERATOR_PASSPHRASE; init also NETHSM_ADMIN_USERNAME and NETHSM_ADMIN_PASSPHRASE."
}

log() { printf '==> %s\n' "$*" >&2; }
die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

api=""
auth=""
curl_args=()

# request USER PASSPHRASE CURL_ARGS...: the credentials reach curl through a private file,
# not through its arguments, which other processes can read.
request() {
  local user=$1 pass=$2
  shift 2
  printf 'user = "%s:%s"\n' "${user}" "${pass}" >"${auth}"
  curl "${curl_args[@]}" -K "${auth}" "$@"
}
operator() { request "${NETHSM_OPERATOR_USERNAME}" "${NETHSM_OPERATOR_PASSPHRASE}" "$@"; }
admin() { request "${NETHSM_ADMIN_USERNAME}" "${NETHSM_ADMIN_PASSPHRASE}" "$@"; }

wait_ready() {
  local i
  for ((i = 0; i < 60; i++)); do
    curl "${curl_args[@]}" "${api}/health/ready" >/dev/null 2>&1 && return 0
    sleep 2
  done
  die "the NetHSM at ${NETHSM_URL} is not ready (unreachable, unprovisioned or locked)"
}

init() {
  : "${NETHSM_ADMIN_USERNAME:?NETHSM_ADMIN_USERNAME is not set}"
  : "${NETHSM_ADMIN_PASSPHRASE:?NETHSM_ADMIN_PASSPHRASE is not set}"
  local key=${NETHSM_KEY_ID} plain iv resp code sum
  wait_ready
  # Only a 404 means the key is missing; bad credentials, TLS or server errors must stop
  # the step instead of generating a second key.
  code=$(admin "${api}/keys/${key}" -o /dev/null -w '%{http_code}' 2>/dev/null || true)
  case ${code} in
  200) ;;
  404)
    # A new key cannot unwrap what an older one wrapped.
    [[ -s ${wrapped} ]] && die "the AES key ${key} is missing but ${wrapped} exists: restore the key"
    log "creating the AES key ${key} on the NetHSM"
    admin "${api}/keys/generate" -d "$(ID="${key}" yq -n -o json -I=0 \
      '.type = "Generic" | .length = 256 | .id = strenv(ID) | .mechanisms = ["AES_Encryption_CBC", "AES_Decryption_CBC"]')" >/dev/null
    ;;
  *) die "looking up the AES key ${key} answered HTTP ${code:-none}, not 200 or 404" ;;
  esac
  if [[ -s ${wrapped} ]]; then
    check_key_id
    log "the store key is already wrapped"
    return 0
  fi
  plain=${NETBIRD_STORE_KEY:-}
  [[ -n ${plain} ]] || plain=$(head -c 32 /dev/urandom | base64 -w0)
  # 32 bytes are two AES blocks: no padding is needed.
  iv=$(head -c 16 /dev/urandom | base64 -w0)
  log "wrapping the store key"
  # The request holds the plaintext key, so it reaches curl on stdin, not in its arguments.
  resp=$(M="${plain}" IV="${iv}" yq -n -o json -I=0 '.mode = "AES_CBC" | .message = strenv(M) | .iv = strenv(IV)' |
    operator "${api}/keys/${key}/encrypt" --data-binary @-)
  # AES-CBC decrypts under a wrong key too, so keep a hash to tell the right key from garbage.
  sum=$(printf '%s' "${plain}" | sha256sum | cut -d ' ' -f 1)
  (
    umask 077
    IV="${iv}" KEY="${key}" SUM="${sum}" yq -p json -o json -I=0 \
      '{"encrypted": .encrypted, "iv": strenv(IV), "key_id": strenv(KEY), "sha256": strenv(SUM)}' <<<"${resp}" >"${wrapped}.tmp"
  )
  mv "${wrapped}.tmp" "${wrapped}"
}

# Files wrapped before key_id and sha256 were recorded have neither, and pass.
check_key_id() {
  local id
  id=$(yq -p json '.key_id // ""' "${wrapped}")
  [[ -z ${id} || ${id} == "${NETHSM_KEY_ID}" ]] ||
    die "${wrapped} was wrapped with the AES key ${id}, not ${NETHSM_KEY_ID}"
}

run() {
  local plain conf sum
  [[ -s ${wrapped} ]] || die "${wrapped} is missing: the init step has not run"
  [[ -r ${template} ]] || die "${template} is missing"
  check_key_id
  wait_ready
  plain=$(operator "${api}/keys/${NETHSM_KEY_ID}/decrypt" \
    -d "$(yq -p json -o json -I=0 '{"mode": "AES_CBC", "encrypted": .encrypted, "iv": .iv}' "${wrapped}")" | yq -p json '.decrypted')
  [[ ${plain} =~ ^[A-Za-z0-9+/]{43}=$ ]] || die "the NetHSM did not return a 32-byte key"
  sum=$(yq -p json '.sha256 // ""' "${wrapped}")
  [[ -z ${sum} || ${sum} == "$(printf '%s' "${plain}" | sha256sum | cut -d ' ' -f 1)" ]] ||
    die "the decrypted store key does not match the wrapped one: wrong AES key or NetHSM"
  conf=$(<"${template}")
  conf=${conf//@ENCRYPTION_KEY@/${plain}}
  (
    umask 077
    printf '%s\n' "${conf}" >"${rendered}"
  )
  unset plain conf NETHSM_OPERATOR_PASSPHRASE
  # exec does not run the EXIT trap, so remove the credential file here.
  rm -f "${auth}"
  exec /go/bin/netbird-server --config "${rendered}"
}

main() {
  case ${1:-} in
  -h | --help)
    usage
    exit 0
    ;;
  init | run) ;;
  *)
    usage >&2
    exit 2
    ;;
  esac
  : "${NETHSM_URL:?NETHSM_URL is not set}"
  : "${NETHSM_KEY_ID:?NETHSM_KEY_ID is not set}"
  : "${NETHSM_OPERATOR_USERNAME:?NETHSM_OPERATOR_USERNAME is not set}"
  : "${NETHSM_OPERATOR_PASSPHRASE:?NETHSM_OPERATOR_PASSPHRASE is not set}"
  api="https://${NETHSM_URL}/api/v1"
  # The tmpfs of the server container when there is one, otherwise /tmp.
  auth=$(mktemp -p "$([[ -d /run/netbird && -w /run/netbird ]] && echo /run/netbird || echo "${TMPDIR:-/tmp}")")
  trap 'rm -f "${auth}"' EXIT
  curl_args=(-sS --fail-with-body --connect-timeout 10 -H "Content-Type: application/json")
  [[ ${NETHSM_INSECURE:-false} == true ]] && curl_args+=(-k)
  [[ -r ${ca} ]] && curl_args+=(--cacert "${ca}")
  "$1"
}

main "$@"
