# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

output "name" {
  value = var.name

  depends_on = [docker_network.this, terraform_data.apple]
}
