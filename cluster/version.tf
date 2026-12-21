# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

terraform {
  required_version = ">= 1.5"

  required_providers {
    docker   = { source = "kreuzwerker/docker", version = "~> 4.7" }
    kind     = { source = "tehcyx/kind", version = "~> 0.13" }
    external = { source = "hashicorp/external", version = "~> 2.3" }
  }
}
