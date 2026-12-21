# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

locals {
  daemons = file("${path.module}/files/daemons")

  config = templatefile("${path.module}/files/frr.conf.tftpl", {
    hostname      = var.hostname
    router_id     = var.router_id
    local_asn     = var.local_asn
    peer_asn      = var.peer_asn
    bgp_password  = var.bgp_password
    listen_ranges = var.listen_ranges
    advertise_v4  = [for n in var.advertise_networks : n if !strcontains(n, ":")]
    advertise_v6  = [for n in var.advertise_networks : n if strcontains(n, ":")]
    accept_set    = length(var.accept_networks) > 0
    accept_v4     = [for n in var.accept_networks : n if !strcontains(n, ":")]
    accept_v6     = [for n in var.accept_networks : n if strcontains(n, ":")]
  })
}
