#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>
#
# Start Cosmian KMS with an HSM behind it. This is the entrypoint of the images built
# by config/cosmian/Dockerfile, which sets HSM_MODE:
#   softhsm  init a SoftHSM2 token, create an AES key-encryption key (KEK) inside it
#            over KMIP, then run the KMS with that KEK so every stored key is wrapped
#            by it at rest. The slot and the KEK id persist in /state.
#   nethsm   use the NetHSM through its PKCS#11 library (slot 0, operator PIN). A KEK
#            is used only when COSMIAN_KEK is set; NetHSM has no AES wrap, so it must
#            be an RSA key that exists on the NetHSM.
# TLS material is taken from /certs (ca.pem, server.pem, server.key, client.pem,
# client.key) when /certs/ca.pem exists; otherwise a development PKI is generated into
# /pki and renewed before it expires. The client certificate has CN=admin, the KMS's
# HSM admin.
set -Eeuo pipefail

if [[ ${1:-} == "-h" || ${1:-} == "--help" ]]; then
  echo "usage: HSM_MODE=softhsm|nethsm TOKEN_PIN=... PKI_P12_PASSWORD=... cosmian-start"
  echo "Container entrypoint: prepares the PKI and the HSM, then runs Cosmian KMS."
  exit 0
fi

: "${HSM_MODE:?HSM_MODE is not set}"
: "${KMIP_PORT:=5696}"
: "${TOKEN_LABEL:=seal-test}"
: "${PKI_P12_PASSWORD:?PKI_P12_PASSWORD is not set}"
: "${COSMIAN_KEK:=}"
: "${KEK_WRAP_ALG:=}"
# openssl reads the password from the environment, not from its arguments.
export PKI_P12_PASSWORD
hsm_admin="admin"

log() { printf '==> %s\n' "$*"; }
port_open() { (exec 3<>"/dev/tcp/127.0.0.1/${KMIP_PORT}") 2>/dev/null; }

server_p12() {
  openssl pkcs12 -export -inkey /pki/server.key -in /pki/server.pem -certfile /pki/ca.pem \
    -out /pki/server.p12 -passout env:PKI_P12_PASSWORD
  chmod 0600 /pki/server.p12
}

# Copy the mounted certificates on every start, so renewals apply on restart.
install_pki() {
  local f mode
  log "using the certificates mounted in /certs"
  for f in ca.pem server.pem server.key client.pem client.key; do
    [[ -r /certs/${f} ]] || {
      echo "error: /certs/${f} is missing or unreadable" >&2; exit 1
    }
    mode=0644
    [[ ${f} == *.key ]] && mode=0600
    install -m "${mode}" "/certs/${f}" "/pki/${f}"
  done
  # A CA key left from a generated PKI does not belong to the mounted CA.
  rm -f /pki/client.p12 /pki/ca.key
  server_p12
}

# Lifetimes in days. A certificate is renewed when it is this close to expiry; the
# CA's margin is the leaf lifetime, so a leaf never outlives its CA.
ca_days=365
leaf_days=30
leaf_margin_days=7

# expires_within FILE DAYS: true if FILE is missing, unreadable or expires by then.
expires_within() {
  ! openssl x509 -checkend "$(($2 * 86400))" -noout -in "$1" >/dev/null 2>&1
}

leaves_expiring() {
  expires_within /pki/ca.pem "${leaf_days}" ||
    expires_within /pki/server.pem "${leaf_margin_days}" ||
    expires_within /pki/client.pem "${leaf_margin_days}"
}

make_pki() {
  local d=/pki n cn
  leaves_expiring || [[ ! -s ${d}/server.p12 ]] || return 0
  if expires_within "${d}/ca.pem" "${leaf_days}" || [[ ! -s ${d}/ca.key ]]; then
    log "generating a development CA in /pki"
    openssl req -x509 -newkey rsa:2048 -nodes -keyout "${d}/ca.key" -out "${d}/ca.pem" -subj "/CN=cosmian-dev-ca" -days "${ca_days}" 2>/dev/null
  fi
  log "issuing development certificates; export the client files again"
  for n in server client; do
    cn=${n}
    [[ ${n} == client ]] && cn=${hsm_admin}
    openssl req -newkey rsa:2048 -nodes -keyout "${d}/${n}.key" -out "${d}/${n}.csr" -subj "/CN=${cn}" 2>/dev/null
    printf 'subjectAltName=DNS:localhost,DNS:cosmian,IP:127.0.0.1\nextendedKeyUsage=serverAuth,clientAuth\n' >"${d}/${n}.ext"
    openssl x509 -req -in "${d}/${n}.csr" -CA "${d}/ca.pem" -CAkey "${d}/ca.key" -CAcreateserial -out "${d}/${n}.pem" -days "${leaf_days}" -extfile "${d}/${n}.ext" 2>/dev/null
  done
  chmod 0600 "${d}"/*.key
  rm -f "${d}/client.p12"
  server_p12
}

# The KMS reads its certificates at start only. Stop it (PID 1) when they are due,
# so that the restart policy brings it back with new ones.
watch_pki() {
  while sleep 3600; do
    if leaves_expiring; then
      log "development certificates are due: restarting to renew them"
      kill -TERM "$$" # the KMS, which replaces this shell
      return 0
    fi
  done
}

softhsm_slot() {
  softhsm2-util --show-slots | awk -v label="${TOKEN_LABEL}" '
    /^Slot / { slot = $2 }
    /^[[:space:]]*Label:/ { sub(/^[[:space:]]*Label:[[:space:]]*/, ""); sub(/[[:space:]]+$/, ""); if ($0 == label) print slot }' | head -n 1
}

if [[ -e /certs/ca.pem ]]; then
  install_pki
  generated_pki=
else
  make_pki
  generated_pki=1
fi
# A browser identity for the web UI login (https://localhost:9998/ui, "Client certificate").
# Older algorithms on purpose: macOS Keychain refuses OpenSSL 3's default PKCS#12 encryption.
if [[ ! -s /pki/client.p12 ]]; then
  openssl pkcs12 -export -inkey /pki/client.key -in /pki/client.pem -certfile /pki/ca.pem -name "${hsm_admin}" \
    -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 -out /pki/client.p12 -passout env:PKI_P12_PASSWORD
  chmod 0600 /pki/client.p12
fi
mkdir -p /state /var/lib/cosmian-kms

case ${HSM_MODE} in
softhsm)
  : "${TOKEN_PIN:?TOKEN_PIN is not set}"
  model=softhsm2
  pin=${TOKEN_PIN}
  if [[ -z "$(softhsm_slot)" ]]; then
    log "initialising a SoftHSM2 token"
    softhsm2-util --init-token --free --label "${TOKEN_LABEL}" --so-pin "${TOKEN_PIN}" --pin "${TOKEN_PIN}"
  fi
  slot=$(softhsm_slot)
  [[ -n ${slot} ]] || {
    echo "error: no SoftHSM2 slot labelled ${TOKEN_LABEL}" >&2; exit 1
  }
  ;;
nethsm)
  : "${NETHSM_OPERATOR_PASSPHRASE:?NETHSM_OPERATOR_PASSPHRASE is not set}"
  model=other
  pin=${NETHSM_OPERATOR_PASSPHRASE}
  slot=0
  ;;
*)
  echo "error: unknown HSM_MODE ${HSM_MODE}" >&2; exit 1
  ;;
esac
log "HSM mode ${HSM_MODE}, model ${model}, slot ${slot}"

export KMS_TLS_P12_FILE=/pki/server.p12 KMS_TLS_P12_PASSWORD=${PKI_P12_PASSWORD}
export KMS_CLIENTS_CA_CERT_FILE=/pki/ca.pem KMS_SOCKET_SERVER_START=true KMS_SOCKET_SERVER_PORT=${KMIP_PORT}
export KMS_SOCKET_SERVER_HOSTNAME=0.0.0.0
# The KMS refuses a client certificate whose CN is its default username, which is
# "admin" unless set: move the default away from the HSM admin's name.
export KMS_DEFAULT_USERNAME=kms

# Passed in the environment to keep the PIN out of the process arguments.
export KMS_HSM_PASSWORD=${pin}

kms_args=(--hsm-model "${model}" --hsm-admin "${hsm_admin}" --hsm-slot "${slot}"
  --database-type sqlite --sqlite-path /var/lib/cosmian-kms/sqlite-data)

kek=${COSMIAN_KEK}
if [[ ${HSM_MODE} == softhsm ]]; then
  if [[ ! -s /state/kek ]]; then
    log "first start: running the KMS once to create the key-encryption key inside the HSM"
    cosmian_kms "${kms_args[@]}" &
    kms_pid=$!
    for ((i = 0; i < 60; i++)); do
      port_open && break
      sleep 1
    done
    port_open || {
      echo "error: the KMS did not open ${KMIP_PORT}" >&2; exit 1
    }
    kek_id="hsm::${slot}::master-kek"
    KMIP_HOST=127.0.0.1 KMIP_PORT=${KMIP_PORT} KMIP_CLIENT_CERT=/pki/client.pem KMIP_CLIENT_KEY=/pki/client.key \
      KMIP_CA_CERT=/pki/ca.pem /opt/venv/bin/python /opt/kmip_probe.py create-hsm "${kek_id}"
    kill "${kms_pid}" 2>/dev/null || true
    for ((i = 0; i < 10; i++)); do
      kill -0 "${kms_pid}" 2>/dev/null || break
      sleep 1
    done
    kill -KILL "${kms_pid}" 2>/dev/null || true
    wait "${kms_pid}" 2>/dev/null || true
    printf '%s\n' "${kek_id}" >/state/kek
  fi
  kek=$(cat /state/kek)
fi

if [[ -n ${kek} ]]; then
  log "key_encryption_key: ${kek}"
  [[ -n ${KEK_WRAP_ALG} ]] && kms_args+=(--key-encryption-key-wrapping-algorithm "${KEK_WRAP_ALG}")
  kms_args+=("${kek}")
else
  log "no key-encryption key configured: stored keys are not wrapped by the HSM"
fi
[[ -n ${generated_pki} ]] && watch_pki &

# Users sign in with a username and password; a client certificate is optional.
# The KMS settings come from kms.toml.tftpl, rendered by Terraform.
# Not the default path, /etc/cosmian/kms.toml: the KMS would load it by itself.
template=/opt/kms.toml
[[ -r ${template} ]] || {
  echo "error: ${template} is missing" >&2; exit 1
}
conf=$(<"${template}")
conf=${conf//@HSM_SLOT@/"${slot}"}
conf=${conf//@TOKEN_PIN@/"${pin}"}
conf=${conf//@KEK@/"${kek}"}
conf=${conf//@P12_PASSWORD@/"${PKI_P12_PASSWORD}"}
(
  umask 077
  printf '%s\n' "${conf}" >/tmp/kms.toml
)
# The authentication server's certificate comes from the same CA.
export SSL_CERT_FILE=/pki/ca.pem
# KMS_* variables are still read, and then demand their matching flags.
unset "${!KMS_@}"
exec cosmian_kms -c /tmp/kms.toml
