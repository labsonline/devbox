# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

locals {
  spec = {
    name         = var.name
    platform     = try(var.build.platform, null) != null ? var.build.platform : var.platform
    keep_locally = coalesce(var.keep_locally, false)
    context      = try(var.build.context, null)
    target       = try(var.build.target, null)
    build_args   = coalesce(try(var.build.build_args, null), {})
  }
}
