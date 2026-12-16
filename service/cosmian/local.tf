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
    "traefik.enable"                                              = "true"
    "traefik.docker.network"                                      = local.network
    "traefik.http.routers.cosmian.rule"                           = "Host(`kms.${var.domain_name}`)"
    "traefik.http.routers.cosmian.entrypoints"                    = "websecure"
    "traefik.http.routers.cosmian.tls"                            = "true"
    "traefik.http.services.cosmian.loadbalancer.server.port"      = "9998"
    "traefik.http.services.cosmian.loadbalancer.server.scheme"    = "https"
    "traefik.http.services.cosmian.loadbalancer.serverstransport" = "cosmian@file"
  }
}
