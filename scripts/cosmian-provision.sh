#!/bin/sh
# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>
#
# Provision (or unlock) the NetHSM test instance of config/cosmian/compose.yml and
# create its keys. POSIX sh: it runs in the curl image, which has no bash.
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
printf 'user = "admin:%s"\n' "$NETHSM_ADMIN_PASSPHRASE" >"$auth"

admin() {
  request -K "$auth" "$@"
}

generate_key() {
  admin "${API}/keys/generate" -d "{\"mechanisms\": [\"RSA_Decryption_OAEP_SHA256\"], \"type\": \"RSA\", \"length\": 2048, \"id\": \"$1\", \"label\": \"$1\"}"
}

while ! curl -f -k -s "${API}/health/alive"; do
  echo "Waiting for NetHSM to be alive..."
  sleep 1
done

state=$(curl -f -k -sS "${API}/health/state")
if echo "${state}" | grep -q "Unprovisioned"; then
  echo "NetHSM unprovisioned. Provisioning now!"
  request "${API}/provision" --data-binary @- <<JSON
{"unlockPassphrase": "${NETHSM_UNLOCK_PASSPHRASE}", "adminPassphrase": "${NETHSM_ADMIN_PASSPHRASE}", "systemTime": "$(date -u '+%Y-%m-%dT%H:%M:%SZ')"}
JSON
  admin "${API}/users/operator" -X PUT --data-binary @- <<JSON
{"role": "Operator", "passphrase": "${NETHSM_OPERATOR_PASSPHRASE}", "realName": "Operator"}
JSON
  # Seal key for OpenBao (docs/OPENBAO.md).
  generate_key bao-root-rsa
  # Key-encryption key for Cosmian KMS. Used only when COSMIAN_KEK is set.
  generate_key cosmian-kek
else
  echo "NetHSM already provisioned!"
  # Unlocking an instance that is not locked is an HTTP error.
  if [ "${NETHSM_AUTO_UNLOCK:-}" = "true" ] && echo "${state}" | grep -q '"Locked"'; then
    echo "Auto unlocking NetHSM now!"
    request "${API}/unlock" --data-binary @- <<JSON
{"passphrase": "${NETHSM_UNLOCK_PASSPHRASE}"}
JSON
  fi
  while ! curl -f -k -s "${API}/health/ready"; do
    echo "Waiting for NetHSM to be ready..."
    sleep 1
  done
fi
echo "Finished provisioning!"
