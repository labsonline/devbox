# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

# Only asked when create_network is not forced, so a forced mode needs no Docker CLI probe.
data "external" "network" {
  count = var.create_network == null ? 1 : 0

  program = [
    "bash", "${path.module}/files/network-state.sh",
    local.network_name, var.network_label, local.network_label_value,
  ]
}

data "docker_network" "existing" {
  count = local.create_network ? 0 : 1
  name  = local.network_name

  lifecycle {
    # FRR's router id and the Cilium BGP peer come from the gateway, so a reused network
    # without an IPv4 gateway must fail here instead of yielding null later.
    postcondition {
      condition     = length([for c in self.ipam_config : c.gateway if c.gateway != null && c.gateway != "" && !strcontains(coalesce(c.gateway, ""), ":")]) > 0
      error_message = "The existing Docker network \"${local.network_name}\" has no IPv4 gateway, which network_gateway needs."
    }
    # kind would create a dual-stack cluster on a network that cannot carry IPv6.
    postcondition {
      condition     = var.subnet_v6 == null || length([for c in self.ipam_config : c.gateway if c.gateway != null && strcontains(coalesce(c.gateway, ""), ":")]) > 0
      error_message = "subnet_v6 is set, but the existing Docker network \"${local.network_name}\" has no IPv6 subnet. Create the network with module-managed IPv6, or remove subnet_v6."
    }
  }
}
