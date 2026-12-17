# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

locals {
  network_name = "kind"
  # Value of the var.network_label key on a network this module created.
  network_label_value = "managed"

  # A network this module made carries the label, so it stays managed on later runs.
  # Only an unlabelled network is reused; kind attaches to it by name.
  create_network = var.create_network != null ? var.create_network : data.external.network.result.foreign != "true"
}
