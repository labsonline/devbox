# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

locals {
  bridge = var.network_mode == "bridge"

  config = {
    "named.conf"         = file("${path.module}/files/named.conf")
    "named.conf.options" = file("${path.module}/files/named.conf.options")

    "named.conf.keys" = templatefile("${path.module}/files/named.conf.keys.tftpl", {
      tsig_grants  = var.tsig_grants
      tsig_secrets = var.tsig_secrets
    })

    "named.conf.local" = templatefile("${path.module}/files/named.conf.local.tftpl", {
      zone        = var.zone
      tsig_grants = var.tsig_grants
      static_ns   = var.static_ns
    })

    "rndc.key" = templatefile("${path.module}/files/rndc.key.tftpl", {
      rndc_secret = var.rndc_secret
    })
  }

  zone_seed = templatefile("${path.module}/files/db.zone.tftpl", {
    zone        = var.zone
    default_ttl = var.default_ttl
    ns_ipv4     = var.ns_ipv4
    ns_ipv6     = var.ns_ipv6
  })
}
