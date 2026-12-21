#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>
set -Eeuo pipefail

usage() {
  echo "usage: cosmian-auth-setup.sh CA_FILE USERNAME"
  echo "Run once: sets the admin password, creates realm kms and one user."
  echo "Reads AUTH_ADMIN_PASSWORD and AUTH_USER_PASSWORD, or prompts for them."
  echo "Needs curl and yq (mikefarah, v4)."
}

main() {
  [[ $# -eq 2 ]] || {
    usage >&2; exit 1
  }
  local ca=$1 user=$2 url=${AUTH_URL:-https://localhost:8443} jar
  [[ -n ${AUTH_ADMIN_PASSWORD:-} ]] || read -rsp "new admin password: " AUTH_ADMIN_PASSWORD
  echo >&2
  [[ -n ${AUTH_USER_PASSWORD:-} ]] || read -rsp "password for ${user}: " AUTH_USER_PASSWORD
  echo >&2
  export AUTH_ADMIN_PASSWORD AUTH_USER_PASSWORD
  jar=$(mktemp)
  trap "rm -f '${jar}'" EXIT

  # Passwords go to curl on stdin, never as arguments.
  send() { curl -sS --fail-with-body -o /dev/null --cacert "${ca}" -b "${jar}" -H 'Content-Type: application/json' "$@"; }

  send -c "${jar}" -u admin:change_me -d '{}' "${url}/login?realm=_"
  yq -n -o json '.realm = "_" | .username = "admin" | .password_input.plaintext = strenv(AUTH_ADMIN_PASSWORD) | .change_password = false' |
    send -X PUT --data-binary @- "${url}/realms/_/userpass/admin"
  send -d '{"id":"kms","auth_params":{"username_password_params":{"allow_expired_passwords":false}},"session_max_age_seconds":3600,"session_max_stale_age_seconds":1800}' "${url}/admins/realms"
  AUTH_USER_NAME=${user} yq -n -o json '.realm = "kms" | .username = strenv(AUTH_USER_NAME) | .password_input.plaintext = strenv(AUTH_USER_PASSWORD) | .change_password = false' |
    send --data-binary @- "${url}/realms/kms/userpass"
  echo "done: sign in to the KMS as ${user}"
}

[[ ${1:-} == -h || ${1:-} == --help ]] && {
  usage; exit 0
}
main "$@"
