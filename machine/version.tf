# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

terraform {
  required_version = ">= 1.6"

  required_providers {
    local = { source = "hashicorp/local", version = "~> 2.5" }
  }
}
