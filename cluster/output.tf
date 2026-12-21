# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

output "context_name" {
  value = "kind-${kind_cluster.this.name}"
}

output "kubeconfig_path" {
  value = kind_cluster.this.kubeconfig_path
}

output "endpoint" {
  value = kind_cluster.this.endpoint
}

output "network_gateway" {
  description = "FRR's router id and the Cilium BGP peer address."
  value = local.create_network ? var.subnet.gateway : [
    for c in data.docker_network.existing[0].ipam_config : c.gateway if c.gateway != null && c.gateway != "" && !strcontains(coalesce(c.gateway, ""), ":")
  ][0]
}
