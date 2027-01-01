#!/bin/sh
# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>
#
# Provision the NetHSM test instance, create its
# keys, then keep it unlocked: a provisioned NetHSM starts Locked after every
# restart. POSIX sh: it runs in the curl image, which has no bash.
# Passphrases must not contain quotes or backslashes (they are embedded in JSON).
set -eu

if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
  echo "usage: NETHSM_UNLOCK_PASSPHRASE=... NETHSM_ADMIN_PASSPHRASE=... NETHSM_OPERATOR_PASSPHRASE=... cosmian-provision.sh"
  exit 0
fi

: "${NETHSM_UNLOCK_PASSPHRASE:?NETHSM_UNLOCK_PASSPHRASE is not set}"
: "${NETHSM_ADMIN_PASSPHRASE:?NETHSM_ADMIN_PASSPHRASE is not set}"
: "${NETHSM_OPERATOR_PASSPHRASE:?NETHSM_OPERATOR_PASSPHRASE is not set}"

API="${NETHSM_URL:-https://nethsm:8443}/api/v1"

# The test instance serves a self-signed certificate, hence -k. An HTTP error
# fails the script.
request() {
  curl -k -sS --fail-with-body "$@" -H "Content-Type: application/json"
}

# Passphrases reach curl through stdin or a private file, never as arguments,
# which other processes can read.
auth=$(mktemp)
trap 'rm -f "$auth"' EXIT
printf 'user = "admin:%s"\n' "${NETHSM_ADMIN_PASSPHRASE}" >"${auth}"

admin() {
  request -K "${auth}" "$@"
}

generate_key() {
  admin "${API}/keys/$1" >/dev/null 2>&1 && return 0
  admin "${API}/keys/generate" -d "{\"mechanisms\": [\"RSA_Decryption_OAEP_SHA256\"], \"type\": \"RSA\", \"length\": 2048, \"id\": \"$1\"}"
}

health_state() {
  curl -f -k -sS "${API}/health/state"
}

# Unlocking an instance that is not locked is an HTTP error.
unlock_if_locked() {
  [ "${NETHSM_AUTO_UNLOCK:-}" = "true" ] || return 0
  case $1 in
  *'"Locked"'*) ;;
  *) return 0 ;;
  esac
  echo "Auto unlocking NetHSM now!"
  request "${API}/unlock" --data-binary @- <<JSON
{"passphrase": "${NETHSM_UNLOCK_PASSPHRASE}"}
JSON
}

# The container healthcheck reads this marker.
ready=/tmp/provisioned
rm -f "${ready}"

# Installed first, so docker stop ends the waits below at once instead of timing out.
trap 'exit 0' TERM INT

# Not /health/alive: it answers 412 once NetHSM is operational, which would stall a
# restarted provisioner. /health/state answers in every state.
while ! state=$(health_state 2>/dev/null); do
  echo "Waiting for NetHSM to be alive..."
  sleep 1
done
if echo "${state}" | grep -q "Unprovisioned"; then
  echo "NetHSM unprovisioned. Provisioning now!"
  request "${API}/provision" --data-binary @- <<JSON
{"unlockPassphrase": "${NETHSM_UNLOCK_PASSPHRASE}", "adminPassphrase": "${NETHSM_ADMIN_PASSPHRASE}", "systemTime": "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"}
JSON
else
  echo "NetHSM already provisioned!"
  unlock_if_locked "${state}"
fi

while ! curl -f -k -s "${API}/health/ready"; do
  echo "Waiting for NetHSM to be ready..."
  sleep 1
done

# Create only what is missing, so an interrupted first run is completed.
admin "${API}/users/operator" >/dev/null 2>&1 ||
  admin "${API}/users/operator" -X PUT --data-binary @- <<JSON
{"role": "Operator", "passphrase": "${NETHSM_OPERATOR_PASSPHRASE}", "realName": "Operator"}
JSON
# Key-encryption key for Cosmian KMS. Used only when COSMIAN_KEK is set.
generate_key cosmian-kek
echo "Finished provisioning!"
touch "${ready}"

# Stay up and unlock the NetHSM again whenever it restarts. An error here is
# retried on the next round.
while :; do
  sleep "${NETHSM_WATCH_INTERVAL:-5}" &
  wait $!
  if state=$(health_state); then
    unlock_if_locked "${state}" || echo "Unlock failed; retrying." >&2
  fi
done
