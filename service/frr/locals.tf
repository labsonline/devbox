# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

locals {
  # Network address and length of every prefix, without repeats.
  listen_ranges      = distinct([for n in var.listen_ranges : "${cidrhost(n, 0)}/${tonumber(split("/", n)[1])}"])
  advertise_networks = distinct([for n in var.advertise_networks : "${cidrhost(n, 0)}/${tonumber(split("/", n)[1])}"])
  accept_networks    = distinct([for n in var.accept_networks : "${cidrhost(n, 0)}/${tonumber(split("/", n)[1])}"])

  daemons = file("${path.module}/files/daemons")

  config = templatefile("${path.module}/files/frr.conf.tftpl", {
    hostname      = var.hostname
    router_id     = var.router_id
    local_asn     = var.local_asn
    peer_asn      = var.peer_asn
    bgp_password  = var.bgp_password
    listen_ranges = local.listen_ranges
    advertise_v4  = [for n in local.advertise_networks : n if !strcontains(n, ":")]
    advertise_v6  = [for n in local.advertise_networks : n if strcontains(n, ":")]
    accept_set    = length(local.accept_networks) > 0
    accept_v4     = [for n in local.accept_networks : n if !strcontains(n, ":")]
    accept_v6     = [for n in local.accept_networks : n if strcontains(n, ":")]
  })
}
