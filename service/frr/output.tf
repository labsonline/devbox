# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

output "container_name" {
  value = module.frr.name
}

output "unsupported" {
  description = "Settings the container backend cannot honour (empty on Docker); see the container/run module."
  value       = module.frr.unsupported
}

# What the peer (the cluster module's bgp input) needs to configure its side: the keys are
# the cluster's point of view, so its local_asn is FRR's peer_asn and the other way round.
output "bgp" {
  description = "The cluster module's bgp object: local_asn (the cluster's, FRR's peer_asn), peer_asn (FRR's) and peer_ipv4 (FRR's router_id). Pass it as bgp = module.frr.bgp. On the apple backend FRR peers from its own container address, not from router_id, so set the cluster's peer_ipv4 to that address instead."
  value = {
    local_asn = var.peer_asn
    peer_asn  = var.local_asn
    peer_ipv4 = var.router_id
  }
}
