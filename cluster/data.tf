# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

data "docker_network" "existing" {
  count = local.is_kind && !local.create_network ? 1 : 0
  name  = local.network_name
}

data "external" "network" {
  count = local.is_kind ? 1 : 0
  program = [
    "bash", "${path.module}/files/network-state.sh",
    local.network_name, var.network_label, local.network_label_value,
  ]
}

data "external" "k0sctl" {
  count   = local.is_k0s ? 1 : 0
  program = ["bash", "-c", "if command -v k0sctl >/dev/null; then echo '{\"found\":\"true\"}'; else echo '{\"found\":\"false\"}'; fi"]
}
