# syntax=docker/dockerfile:1.7.0

# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>
#
# BIND with its DNSSEC keys on a NetHSM. ubuntu/bind9 is a chiseled image with no
# shell or package manager, so the OpenSSL pkcs11 provider (it needs only libc and
# libssl, which the image has) and the NetHSM PKCS#11 library are fetched in a build
# stage and copied over. The NetHSM library is x86_64 only.

ARG BIND_IMAGE_TAG
ARG UBUNTU_TAG=26.04

FROM ubuntu:${UBUNTU_TAG} AS fetch
ARG NETHSM_PKCS11_VERSION=v3.0.1
ARG NETHSM_PKCS11_SHA256=79e799a50080b24be3171d14e3db5c4e8a054215e16ec388cbcdd27a84fbe491
# checkov:skip=CKV_DOCKER_9
RUN apt-get update \
 && apt-get install -y --no-install-recommends pkcs11-provider \
 && rm -rf /var/lib/apt/lists/*
# checkov:skip=CKV_DOCKER_4: COPY cannot fetch a URL; the checksum pins the file.
ADD --checksum=sha256:${NETHSM_PKCS11_SHA256} --chmod=0755 \
  https://github.com/Nitrokey/nethsm-pkcs11/releases/download/${NETHSM_PKCS11_VERSION}/nethsm-pkcs11-${NETHSM_PKCS11_VERSION}-x86_64-linux-glibc.so \
  /libnethsm_pkcs11.so

# checkov:skip=CKV_DOCKER_7
FROM ubuntu/bind9:${BIND_IMAGE_TAG}
COPY --from=fetch /usr/lib/x86_64-linux-gnu/ossl-modules/pkcs11.so /usr/lib/x86_64-linux-gnu/ossl-modules/pkcs11.so
COPY --from=fetch /libnethsm_pkcs11.so /usr/lib/nethsm/libnethsm_pkcs11.so
# Enables the pkcs11 provider next to the default one; rendered by Terraform.
ENV OPENSSL_CONF=/etc/bind/openssl.cnf
