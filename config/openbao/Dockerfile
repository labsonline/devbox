# OpenBao with SoftHSM2 Support
# Based on openbao-hsm-ubi with added SoftHSM2

FROM ghcr.io/openbao/openbao-hsm-ubi:latest AS builder

USER root

# Install build dependencies for SoftHSM2
RUN microdnf install -y \
    autoconf \
    automake \
    cmake \
    gcc \
    gcc-c++ \
    git \
    libtool \
    make \
    openssl-devel \
    sqlite \
    sqlite-devel

# Build SoftHSM2 from source
# The 2.6.1 release (2020) does not compile against OpenSSL built without
# ENGINE support (RHEL 10); the develop branch auto-detects and skips engines.
ARG SOFTHSM2_COMMIT=c26ef0adf470d03ea784230bae5dfa7f094febda

WORKDIR /tmp
RUN <<EOF
git clone https://github.com/opendnssec/SoftHSMv2.git
git -C SoftHSMv2 checkout "${SOFTHSM2_COMMIT}"
EOF

WORKDIR /tmp/SoftHSMv2
RUN <<EOF
autoreconf -fi
./configure \
  --prefix=/usr/local \
  --with-openssl=/usr \
  --with-objectstore-backend-db \
  --disable-gost
make -j$(nproc)
make install
EOF

# FIXME: Build OpenBao external secrets engine plugins (aws/gcp/azure)
# Build on $BUILDPLATFORM and cross-compile for $TARGETPLATFORM (no QEMU needed).
# FROM --platform=$BUILDPLATFORM golang:1.25 AS plugin-builder

# ARG TARGETOS
# ARG TARGETARCH

# # Can be a tag, branch, commit SHA, or "latest".
# ARG OPENBAO_PLUGINS_VERSION=latest

# ENV CGO_ENABLED=0
# ENV GOPROXY=https://proxy.golang.org,direct

# # Allow Go to fetch a newer toolchain if the plugins module requires one
# ENV GOTOOLCHAIN=auto

# RUN --mount=type=cache,target=/go/pkg/mod --mount=type=cache,target=/root/.cache/go-build <<EOF
# set -eux

# build_plugin() {
#   name="$1"
#   shift
#   for path in "$@"; do
#     if GOBIN=/out GOOS=$TARGETOS GOARCH=$TARGETARCH go install "${path}@${OPENBAO_PLUGINS_VERSION}"; then
#       echo "built ${name} from ${path}"
#       return 0
#     fi
#     echo "WARN: failed ${path}, trying next"
#   done
#   echo "FATAL: could not build ${name}" >&2
#   exit 1
# }

# ensure_name() {
#   want="$2"
#   if [ ! -x "/out/${want}" ] && [ -x "/out/$1" ]; then mv "/out/$1" "/out/${want}"; fi
# }

# mkdir -p /out

# build_plugin openbao-plugin-secrets-aws \
#   github.com/openbao/openbao-plugins/secrets/aws \
#   github.com/openbao/openbao-plugins/plugins/secrets/aws \
#   github.com/openbao/openbao-plugins/cmd/openbao-plugin-secrets-aws \
#   github.com/openbao/openbao-plugins/plugins/secrets/aws/cmd/openbao-plugin-secrets-aws \
#   github.com/openbao/openbao-plugins/secrets/aws/cmd/openbao-plugin-secrets-aws
# ensure_name aws openbao-plugin-secrets-aws

# build_plugin openbao-plugin-secrets-gcp \
#   github.com/openbao/openbao-plugins/secrets/gcp \
#   github.com/openbao/openbao-plugins/plugins/secrets/gcp \
#   github.com/openbao/openbao-plugins/cmd/openbao-plugin-secrets-gcp \
#   github.com/openbao/openbao-plugins/plugins/secrets/gcp/cmd/openbao-plugin-secrets-gcp \
#   github.com/openbao/openbao-plugins/secrets/gcp/cmd/openbao-plugin-secrets-gcp
# ensure_name gcp openbao-plugin-secrets-gcp

# build_plugin openbao-plugin-secrets-azure \
#   github.com/openbao/openbao-plugins/secrets/azure \
#   github.com/openbao/openbao-plugins/plugins/secrets/azure \
#   github.com/openbao/openbao-plugins/cmd/openbao-plugin-secrets-azure \
#   github.com/openbao/openbao-plugins/plugins/secrets/azure/cmd/openbao-plugin-secrets-azure \
#   github.com/openbao/openbao-plugins/secrets/azure/cmd/openbao-plugin-secrets-azure
# ensure_name azure openbao-plugin-secrets-azure
# EOF

# Create production image
FROM ghcr.io/openbao/openbao-hsm-ubi:latest

USER root

# Install runtime dependencies
RUN <<EOF
microdnf install -y \
  gnutls-utils \
  libstdc++ \
  openssl
microdnf clean all
rm -rf /var/cache/yum
EOF

# Copy SoftHSM2 from builder
COPY --from=builder /usr/local/bin/softhsm2-* /usr/local/bin/
COPY --from=builder /usr/local/lib/softhsm/ /usr/local/lib/softhsm/
COPY --from=builder /usr/local/share/man/man1/ /usr/local/share/man/man1/
COPY --from=builder /usr/local/etc/softhsm2.conf /usr/local/etc/softhsm2.conf
COPY --from=builder /usr/local/var/lib/softhsm/ /usr/local/var/lib/softhsm/

RUN <<EOF
# Create necessary directories
mkdir -p \
  /etc/softhsm \
  /usr/local/lib/openbao/plugins \
  /usr/local/var/lib/softhsm/tokens \
  /var/lib/softhsm/tokens

# Set up SoftHSM2 configuration
echo "directories.tokendir = /var/lib/softhsm/tokens" > /etc/softhsm/softhsm2.conf
echo "objectstore.backend = file" >> /etc/softhsm/softhsm2.conf
echo "log.level = INFO" >> /etc/softhsm/softhsm2.conf
echo "slots.removable = false" >> /etc/softhsm/softhsm2.conf
echo "slots.mechanisms = ALL" >> /etc/softhsm/softhsm2.conf
ln -sf /etc/softhsm/softhsm2.conf /etc/softhsm2.conf
ln -sf /etc/softhsm/softhsm2.conf /usr/local/etc/softhsm2.conf
EOF

# Set environment variables for SoftHSM2
ENV SOFTHSM2_CONF=/etc/softhsm/softhsm2.conf
ENV PKCS11_LIB=/usr/local/lib/softhsm/libsofthsm2.so
ENV OPENBAO_PLUGIN_DIR=/usr/local/lib/openbao/plugins

RUN <<EOF
# Update library path
echo "/usr/local/lib/softhsm" > /etc/ld.so.conf.d/softhsm.conf && ldconfig

# Fix permissions
chown -R openbao:openbao /var/lib/softhsm
chmod 755 /usr/local/lib/softhsm/libsofthsm2.so
chmod 755 /var/lib/softhsm
EOF

# FIXME: Copy external plugins
# COPY --from=plugin-builder /out/openbao-plugin-secrets-aws /usr/local/lib/openbao/plugins/
# COPY --from=plugin-builder /out/openbao-plugin-secrets-azure /usr/local/lib/openbao/plugins/
# COPY --from=plugin-builder /out/openbao-plugin-secrets-gcp /usr/local/lib/openbao/plugins/

# Add entrypoint wrapper for SoftHSM key bootstrap
COPY entrypoint.sh /usr/local/bin/openbao-entrypoint.sh
RUN <<EOF
chmod +x /usr/local/bin/openbao-entrypoint.sh
chown -R openbao:openbao /usr/local/lib/openbao/plugins
EOF

# Add metadata labels
LABEL org.opencontainers.image.title="OpenBao with SoftHSM2" \
  org.opencontainers.image.vendor="ANSELMES" \
  org.opencontainers.image.description="OpenBao HSM-enabled with SoftHSM2" \
  org.opencontainers.image.url="https://github.com/anselmes/images" \
  org.opencontainers.image.source="https://github.com/anselmes/images" \
  org.opencontainers.image.licenses="MPL-2.0"

# Switch back to openbao user
USER openbao

# 200 only when initialized, unsealed, and active; tries TLS first,
# then plain HTTP for dev mode
HEALTHCHECK --interval=10s --timeout=5s --start-period=30s --retries=5 \
  CMD curl -kfs https://127.0.0.1:8200/v1/sys/health \
  || curl -fs http://127.0.0.1:8200/v1/sys/health

# Default entrypoint + command
ENTRYPOINT ["/usr/local/bin/openbao-entrypoint.sh"]
CMD ["server", "-dev", "-dev-no-store-token"]
