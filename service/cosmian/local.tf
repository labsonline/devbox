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

  volumes = {
    pki    = "/pki"
    state  = "/state"
    db     = "/var/lib/cosmian-kms"
    tokens = "/var/lib/softhsm/tokens"
  }

  traefik_labels = var.domain_name == null ? {} : {
    "traefik.enable"                                        = "true"
    "traefik.docker.network"                                = local.network
    "traefik.tcp.routers.cosmian.rule"                      = "HostSNI(`kms.${var.domain_name}`)"
    "traefik.tcp.routers.cosmian.entrypoints"               = "websecure"
    "traefik.tcp.routers.cosmian.tls.passthrough"           = "true"
    "traefik.tcp.services.cosmian.loadbalancer.server.port" = "9998"
  }
}
