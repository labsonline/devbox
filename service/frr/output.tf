# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

output "container_name" {
  value = docker_container.frr.name
}

# What the peer (e.g.: Cilium) needs to configure its side
output "bgp" {
  value = {
    local_asn = var.local_asn
    peer_asn  = var.peer_asn
    address   = var.router_id
  }
}
