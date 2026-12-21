# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

data "docker_network" "existing" {
  count = local.is_kind && !local.create_network ? 1 : 0
  name  = local.network_name

  lifecycle {
    # FRR's router id and the Cilium BGP peer come from the gateway, so a reused network
    # without an IPv4 gateway must fail here instead of yielding null later.
    postcondition {
      condition     = length([for c in self.ipam_config : c.gateway if try(c.gateway != "" && !strcontains(c.gateway, ":"), false)]) > 0
      error_message = "The existing Docker network \"${local.network_name}\" has no IPv4 gateway, which network_gateway needs."
    }
    # kind would create a dual-stack cluster on a network that cannot carry IPv6.
    postcondition {
      condition     = var.subnet_v6 == null || length([for c in self.ipam_config : c.gateway if try(strcontains(c.gateway, ":"), false)]) > 0
      error_message = "subnet_v6 is set, but the existing Docker network \"${local.network_name}\" has no IPv6 subnet. Create the network with module-managed IPv6, or remove subnet_v6."
    }
  }
}

# Only asked for kind when create_network is not forced, so a forced mode needs no Docker CLI probe.
data "external" "network" {
  count = local.is_kind && var.create_network == null ? 1 : 0

  program = [
    "bash", "${path.module}/files/network-state.sh",
    local.network_name, var.network_label, local.network_label_value,
  ]
}

data "external" "k0sctl" {
  count   = local.is_k0s ? 1 : 0
  program = ["bash", "-c", "if command -v k0sctl >/dev/null; then echo '{\"found\":\"true\"}'; else echo '{\"found\":\"false\"}'; fi"]
}

data "external" "container_cli" {
  count   = local.is_apple ? 1 : 0
  program = ["bash", "-c", "if command -v container >/dev/null; then echo '{\"found\":\"true\"}'; else echo '{\"found\":\"false\"}'; fi"]
}

# The API address and the gateway of the node's network are only known once the cluster is up.
data "external" "apple_info" {
  depends_on = [terraform_data.apple_node]

  count   = local.is_apple ? 1 : 0
  program = [local.apple_driver, "info", "cluster"]
  query   = { name = var.name, kubeconfig = abspath(var.kubeconfig_path) }
}
