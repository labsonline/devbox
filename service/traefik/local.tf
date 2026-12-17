# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

locals {
  cert_dir = "/etc/traefik/certs"

  tls_files = {
    certFile = "${local.cert_dir}/tls.crt"
    keyFile  = "${local.cert_dir}/tls.key"
  }

  dynamic_config = yamlencode({
    tls = {
      certificates = [local.tls_files]
      stores       = { default = { defaultCertificate = local.tls_files } }
    }
    http = {
      serversTransports = {
        cosmian = {
          serverName = var.kms_server_name # default "cosmin"; must be a SAN of the KMS cert
          rootCAs    = ["${local.cert_dir}/kms-ca.crt"]
        }
      }
    }
  })

  command = [
    "--log.level=INFO",
    "--accesslog=true",
    "--providers.docker=true",
    "--providers.docker.exposedbydefault=false",
    "--providers.file.directory=/etc/traefik/dynamic",
    "--entrypoints.web.address=:80",
    "--entrypoints.web.http.redirections.entrypoint.to=websecure",
    "--entrypoints.web.http.redirections.entrypoint.scheme=https",
    "--entrypoints.websecure.address=:443",
    # Long-lived gRPC streams
    "--entrypoints.websecure.transport.respondingTimeouts.readTimeout=0",
    "--entrypoints.websecure.transport.respondingTimeouts.writeTimeout=0",
    "--entrypoints.websecure.transport.respondingTimeouts.idleTimeout=0",
    # TLS passthrough to Cosmian
    "--entrypoints.kms-mtls.address=:9998",
    "--entrypoints.kmip.address=:5696",
    "--entrypoints.kms-auth.address=:8443",
    "--serverstransport.forwardingtimeouts.responseheadertimeout=0s",
    "--serverstransport.forwardingtimeouts.idleconntimeout=0s",
    "--ping=true",
  ]
}
