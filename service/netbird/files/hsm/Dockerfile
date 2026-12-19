# syntax=docker/dockerfile:1.7.0

# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>
#
# NetBird server whose store encryption key is wrapped by a NetHSM. The upstream image
# plus curl and jq for the NetHSM REST API, and a wrapper that decrypts the key into a
# tmpfs before it starts the server. Runs on any architecture: no PKCS#11 library.

ARG SERVER_IMAGE_TAG
# checkov:skip=CKV_DOCKER_7
FROM netbirdio/netbird-server:${SERVER_IMAGE_TAG}

# checkov:skip=CKV_DOCKER_9
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl jq \
 && rm -rf /var/lib/apt/lists/*
COPY --chmod=0755 netbird-start.sh /usr/local/bin/netbird-start
ENTRYPOINT ["/usr/local/bin/netbird-start"]
CMD ["run"]
