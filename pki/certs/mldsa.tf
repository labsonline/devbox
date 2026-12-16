# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

resource "terraform_data" "mldsa" {
  count = var.mldsa_enabled ? 1 : 0

  triggers_replace = [
    filesha256("${path.module}/files/mldsa.py"),
    var.name,
    var.leaves,
  ]

  provisioner "local-exec" {
    command = "uv run \"$SCRIPT\""
    environment = {
      SCRIPT = "${path.module}/files/mldsa.py"
      OUTPUT = "${var.output_dir}/mldsa"
      NAME   = var.name
      LEAVES = jsonencode(var.leaves)
    }
  }
}
