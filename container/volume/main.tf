# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

resource "docker_volume" "this" {
  count = var.backend == "docker" ? 1 : 0
  name  = var.name

  lifecycle {
    prevent_destroy = true # volumes hold keys, tokens and databases
  }
}

resource "terraform_data" "apple" {
  count = var.backend == "apple" ? 1 : 0

  triggers_replace = [local.spec]

  provisioner "local-exec" {
    command     = "${path.module}/../../scripts/container-driver.py up volume"
    environment = { SPEC = jsonencode(local.spec) }
  }

  provisioner "local-exec" {
    when        = destroy
    command     = "${path.module}/../../scripts/container-driver.py down volume"
    environment = { SPEC = jsonencode(self.triggers_replace[0]) }
  }

  lifecycle {
    prevent_destroy = true # volumes hold keys, tokens and databases
  }
}
