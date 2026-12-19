# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

resource "terraform_data" "install" {
  triggers_replace = [var.reinstall_token]

  provisioner "local-exec" {
    interpreter = ["/usr/bin/env", "bash", "-c"]
    command     = "uv run --script '${local.script}' install"
    environment = local.env
  }

  provisioner "local-exec" {
    interpreter = ["/usr/bin/env", "bash", "-c"]
    command     = "uv run --script '${local.script}' wait"
    environment = local.env
  }
}
