# syntax=docker/dockerfile:1.7.0

# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>
#
# Cosmian KMS with an HSM behind it, for the profiles in compose.yml. The upstream
# image is a minimal rootfs with no package manager, so this takes a Debian base,
# copies the KMS binary and its OpenSSL files over, and adds the HSM's PKCS#11
# library per target:
#   softhsm  SoftHSM2 from Debian (runs on arm64 and amd64)
#   nethsm   the NetHSM PKCS#11 library as /lib/libkmshsm.so (amd64 only)
# The build needs two named contexts, set in compose.yml: `scripts` and `tools`.
# Development use: PyKMIP is only the client that creates the HSM key-encryption
# key on first start.

ARG COSMIAN_IMAGE_TAG=5.30.0
# checkov:skip=CKV_DOCKER_7
FROM ghcr.io/cosmian/kms:${COSMIAN_IMAGE_TAG} AS kms

FROM debian:trixie-20261123-slim AS base

# checkov:skip=CKV_DOCKER_9
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates openssl python3 python3-venv \
 && rm -rf /var/lib/apt/lists/* \
 && python3 -m venv /opt/venv \
 && /opt/venv/bin/pip install --no-cache-dir pykmip==0.11.0 \
 && groupadd --system --gid 65532 nonroot \
 && useradd --system --uid 65532 --gid 65532 --no-create-home --home-dir /var/lib/cosmian-kms nonroot \
 && install -d -o 65532 -g 65532 /pki /state /var/lib/cosmian-kms

COPY --from=kms /bin/cosmian_kms /usr/local/bin/cosmian_kms
COPY --from=kms /usr/local/cosmian /usr/local/cosmian
COPY kmip_probe.py /opt/kmip_probe.py
COPY --chmod=0755 cosmian-entrypoint.sh /usr/local/bin/cosmian-start
RUN cosmian_kms --version

WORKDIR /var/lib/cosmian-kms
# Health is checked by compose.
HEALTHCHECK NONE
ENTRYPOINT ["/usr/local/bin/cosmian-start"]

FROM base AS softhsm
# A config of our own: Debian's is readable only by the softhsm group.
RUN apt-get update \
 && apt-get install -y --no-install-recommends softhsm2 \
 && rm -rf /var/lib/apt/lists/* \
 && if [ ! -e /usr/lib/softhsm/libsofthsm2.so ]; then \
      mkdir -p /usr/lib/softhsm \
      && ln -s "$(find /usr/lib -name libsofthsm2.so | head -n 1)" /usr/lib/softhsm/libsofthsm2.so; \
    fi \
 && ls -l /usr/lib/softhsm/libsofthsm2.so \
 && printf 'directories.tokendir = /var/lib/softhsm/tokens\nobjectstore.backend = file\n' >/etc/softhsm2-kms.conf \
 && chmod 0755 /var/lib/softhsm \
 && install -d -o 65532 -g 65532 /var/lib/softhsm/tokens
ENV HSM_MODE=softhsm
ENV SOFTHSM2_CONF=/etc/softhsm2-kms.conf
USER 65532:65532

FROM base AS nethsm
ARG NETHSM_PKCS11_VERSION=v3.0.1
ARG NETHSM_PKCS11_SHA256=79e799a50080b24be3171d14e3db5c4e8a054215e16ec388cbcdd27a84fbe491
# checkov:skip=CKV_DOCKER_4: COPY cannot fetch a URL; the checksum pins the file.
ADD --checksum=sha256:${NETHSM_PKCS11_SHA256} --chmod=0755 \
  https://github.com/Nitrokey/nethsm-pkcs11/releases/download/${NETHSM_PKCS11_VERSION}/nethsm-pkcs11-${NETHSM_PKCS11_VERSION}-x86_64-linux-glibc.so \
  /lib/libkmshsm.so
ENV HSM_MODE=nethsm
USER 65532:65532
