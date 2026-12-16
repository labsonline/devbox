# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

locals {
  network_label = "es.anselm.cosmian"
}

data "external" "network" {
  program = ["bash", "${path.module}/scripts/network-check.sh", var.network_name, local.network_label]
}

resource "docker_network" "this" {
  count = data.external.network.result.create == "true" ? 1 : 0
  name  = var.network_name

  labels {
    label = local.network_label
    value = "managed"
  }

  lifecycle {
    ignore_changes = [ipv6] # the Docker daemon picks the default
  }
}
