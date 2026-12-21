# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

output "context_name" {
  description = "kubectl context. null for k0s: k0sctl chooses the name, so read it from the kubeconfig. The apple engine reads it from the kubeconfig."
  value       = local.is_kind ? "kind-${kind_cluster.this[0].name}" : local.is_apple ? data.external.apple_info[0].result.context : null
}

output "kubeconfig_path" {
  value      = local.is_kind ? kind_cluster.this[0].kubeconfig_path : var.kubeconfig_path
  depends_on = [terraform_data.k0s_kubeconfig, terraform_data.kind_kubeconfig, terraform_data.apple_node]
}

output "endpoint" {
  value      = local.is_kind ? kind_cluster.this[0].endpoint : local.is_apple ? data.external.apple_info[0].result.endpoint : "https://${strcontains(local.k0s_endpoint_address, ":") ? "[${local.k0s_endpoint_address}]" : local.k0s_endpoint_address}:6443"
  depends_on = [terraform_data.k0s_kubeconfig, terraform_data.kind_kubeconfig, terraform_data.apple_node]
}

output "network_gateway" {
  description = "FRR's router id and the Cilium BGP peer address. The apple provider reports its vmnet network's gateway; null for k0s."
  value = local.is_apple ? data.external.apple_info[0].result.gateway : !local.is_kind ? null : local.create_network ? var.subnet.gateway : [
    for c in data.docker_network.existing[0].ipam_config : c.gateway if try(c.gateway != "" && !strcontains(c.gateway, ":"), false)
  ][0]
}
