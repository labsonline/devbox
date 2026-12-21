# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

resource "docker_network" "this" {
  count = var.backend == "docker" ? 1 : 0
  name  = var.name

  dynamic "labels" {
    for_each = var.labels
    content {
      label = labels.key
      value = labels.value
    }
  }

  dynamic "ipam_config" {
    for_each = var.ipam_config
    content {
      subnet      = ipam_config.value.subnet
      gateway     = ipam_config.value.gateway
      ip_range    = ipam_config.value.ip_range
      aux_address = ipam_config.value.aux_address
    }
  }

  lifecycle {
    # The daemon picks the IPv6 default and may add an IPv6 pool, which reads as drift
    ignore_changes = [ipv6, ipam_config]
  }
}

resource "terraform_data" "apple" {
  count = var.backend == "apple" ? 1 : 0

  triggers_replace = [local.spec]

  provisioner "local-exec" {
    command     = "${path.module}/../../scripts/container-driver.py up network"
    environment = { SPEC = jsonencode(local.spec) }
  }

  provisioner "local-exec" {
    when        = destroy
    command     = "${path.module}/../../scripts/container-driver.py down network"
    environment = { SPEC = jsonencode(self.triggers_replace[0]) }
  }
}
