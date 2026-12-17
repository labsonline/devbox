# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

terraform {
  required_version = ">= 1.5"

  required_providers {
    local    = { source = "hashicorp/local", version = "~> 2.5" }
    external = { source = "hashicorp/external", version = "~> 2.3" }
    docker   = { source = "kreuzwerker/docker", version = "~> 4.7" }
    kind     = { source = "tehcyx/kind", version = "~> 0.13" }
  }
}
