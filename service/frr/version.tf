# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

terraform {
  required_version = ">= 1.4"

  required_providers {
    docker = { source = "kreuzwerker/docker", version = "~> 4.7" }
  }
}
