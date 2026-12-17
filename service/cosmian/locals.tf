# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

locals {
  certs = {
    "ca.pem"     = var.tls.ca
    "server.pem" = var.tls.server_cert
    "server.key" = var.tls.server_key
    "client.pem" = var.tls.client_cert
    "client.key" = var.tls.client_key
  }

  # Reading the resource's name makes containers wait for a created network.
  network = try(docker_network.this[0].name, var.network_name)

  kms_config = templatefile("${path.module}/files/kms.toml.tftpl", {
    public_url = var.domain_name == null ? null : "https://kms.${var.domain_name}"
  })

  volumes = {
    pki    = "/pki"
    state  = "/state"
    db     = "/var/lib/cosmian-kms"
    tokens = "/var/lib/softhsm/tokens"
  }

  traefik_labels = var.domain_name == null ? {} : {
    "traefik.enable"                                              = "true"
    "traefik.docker.network"                                      = local.network
    "traefik.http.routers.cosmian.rule"                           = "Host(`kms.${var.domain_name}`)"
    "traefik.http.routers.cosmian.entrypoints"                    = "websecure"
    "traefik.http.routers.cosmian.tls"                            = "true"
    "traefik.http.services.cosmian.loadbalancer.server.port"      = "9998"
    "traefik.http.services.cosmian.loadbalancer.server.scheme"    = "https"
    "traefik.http.services.cosmian.loadbalancer.serverstransport" = "cosmian@file"
  }

  # Cosmian authentication server
  auth_files = {
    "auth_verifier.toml" = <<-TOML
      host_name = "0.0.0.0"
      host_port = 8443

      [tls_params]
      server_private_key = "/etc/cosmian/server.key"
      server_certificate = "/etc/cosmian/server.pem"
      server_ca_chain    = "/etc/cosmian/ca.pem"

      [session_jwt_params]
      jwt_ec_private_key = "/etc/cosmian/jwt.key"
      jwt_ec_public_key  = "/etc/cosmian/jwt.pub"

      [database_params]
      backend        = "sqlite"
      connection_url = "sqlite:///data/auth.db"
    TOML
    "ca.pem"             = var.tls.ca
    "server.pem"         = var.tls.auth_cert
    "server.key"         = var.tls.auth_key
    "jwt.key"            = tls_private_key.session.private_key_pem_pkcs8
    "jwt.pub"            = tls_private_key.session.public_key_pem
  }
}
