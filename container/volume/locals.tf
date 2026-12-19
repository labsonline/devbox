# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

locals {
  spec = {
    name        = var.name
    owner       = var.owner
    chown_image = var.chown_image
  }
}
