# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

resource "docker_image" "this" {
  count = var.backend == "docker" ? 1 : 0

  name         = var.name
  platform     = var.platform
  keep_locally = var.keep_locally
  triggers     = var.triggers

  dynamic "build" {
    for_each = var.build == null ? [] : [var.build]
    content {
      context    = build.value.context
      target     = build.value.target
      platform   = build.value.platform
      build_args = build.value.build_args
    }
  }
}

resource "terraform_data" "apple" {
  count = var.backend == "apple" ? 1 : 0

  triggers_replace = [local.spec, var.triggers]

  provisioner "local-exec" {
    command     = "${path.module}/../../scripts/container-driver.py up image"
    environment = { SPEC = jsonencode(local.spec) }
  }

  provisioner "local-exec" {
    when        = destroy
    command     = "${path.module}/../../scripts/container-driver.py down image"
    environment = { SPEC = jsonencode(self.triggers_replace[0]) }
  }
}
