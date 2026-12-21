# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

terraform {
  required_version = ">= 1.5"

  required_providers {
    external = { source = "hashicorp/external", version = "~> 2.3" }
    tls      = { source = "hashicorp/tls", version = "~> 4.0" }
    docker   = { source = "kreuzwerker/docker", version = "~> 4.7" }
  }
}
