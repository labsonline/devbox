# syntax=docker/dockerfile:1.7.0

# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>
#
# NetBird server whose store encryption key is wrapped by a NetHSM. The upstream image
# plus curl and yq for the NetHSM REST API, and a wrapper that decrypts the key into a
# tmpfs before it starts the server. Runs on any architecture: no PKCS#11 library.

ARG SERVER_IMAGE_TAG
# checkov:skip=CKV_DOCKER_7
FROM netbirdio/netbird-server:${SERVER_IMAGE_TAG}

# Debian's yq package is a different tool (a Python wrapper), so install mikefarah's static binary,
# pinned by version and checksum for each architecture (from the release's checksums file).
ARG TARGETARCH
ARG YQ_VERSION=v4.55.1
ARG YQ_SHA256_AMD64=6e92be74575f4a03255b0aff9f7fcba37071a26c955387d4f62ca21ed4e190e9
ARG YQ_SHA256_ARM64=69d0349df0e6b6bcedc7261d4672c09169505fbbbce277e4a20dcec8ee7580e9

# checkov:skip=CKV_DOCKER_9
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl \
 && rm -rf /var/lib/apt/lists/* \
 && case "${TARGETARCH}" in \
      amd64) sha="${YQ_SHA256_AMD64}" ;; \
      arm64) sha="${YQ_SHA256_ARM64}" ;; \
      *) echo "no yq checksum for ${TARGETARCH}" >&2; exit 1 ;; \
    esac \
 && curl -fsSL -o /usr/local/bin/yq "https://github.com/mikefarah/yq/releases/download/${YQ_VERSION}/yq_linux_${TARGETARCH}" \
 && echo "${sha}  /usr/local/bin/yq" | sha256sum -c - \
 && chmod 0755 /usr/local/bin/yq
COPY --chmod=0755 netbird-start.sh /usr/local/bin/netbird-start
ENTRYPOINT ["/usr/local/bin/netbird-start"]
CMD ["run"]
