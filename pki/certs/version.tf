# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

terraform {
  required_version = ">= 1.5"

  required_providers {
    tls   = { source = "hashicorp/tls", version = ">= 4.2.1, < 5.0" }
    local = { source = "hashicorp/local", version = "~> 2.5" }
  }
}
