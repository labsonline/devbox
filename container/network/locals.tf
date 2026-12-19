# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

locals {
  spec = {
    name   = var.name
    labels = var.labels
    subnet = try(var.ipam_config[0].subnet, null)
  }
}
