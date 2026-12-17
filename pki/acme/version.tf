# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

terraform {
  required_version = ">= 1.4"

  required_providers {
    tls   = { source = "hashicorp/tls", version = "~> 4.0" }
    local = { source = "hashicorp/local", version = "~> 2.5" }
    acme  = { source = "vancluever/acme", version = "~> 2.48" }
  }
}
