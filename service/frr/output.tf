# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

output "container_name" {
  value = module.frr.name
}

# What the peer (the cluster module's bgp input) needs to configure its side: the keys are
# the cluster's point of view, so its local_asn is FRR's peer_asn and the other way round.
output "bgp" {
  description = "The cluster module's bgp object: local_asn (the cluster's, FRR's peer_asn), peer_asn (FRR's) and peer_ipv4 (FRR's router_id). Pass it as bgp = module.frr.bgp."
  value = {
    local_asn = var.peer_asn
    peer_asn  = var.local_asn
    peer_ipv4 = var.router_id
  }
}
