# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

data "external" "network" {
  program = ["bash", "${path.module}/../../scripts/network-check.sh", var.network_name, var.network_label, var.container_backend]
}
