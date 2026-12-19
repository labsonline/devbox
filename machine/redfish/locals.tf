# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

locals {
  script = "${path.module}/files/redfish.py"

  # Environment, not argv: keeps the password out of process listings and logs
  env = {
    REDFISH_URL          = var.endpoint
    REDFISH_USERNAME     = var.username
    REDFISH_PASSWORD     = var.password
    REDFISH_INSECURE     = tostring(var.insecure_tls)
    REDFISH_SYSTEM       = var.system_id == null ? "" : var.system_id
    REDFISH_BOOT_MODE    = var.boot_mode == null ? "" : var.boot_mode
    REDFISH_RESET        = var.reset_type
    REDFISH_TIMEOUT      = tostring(var.wait_timeout)
    REDFISH_HTTP_TIMEOUT = tostring(var.request_timeout)
    REDFISH_WAIT_HOST    = var.wait_for_host == null ? "" : var.wait_for_host
    MEDIA_URL            = var.media_url
    MEDIA_SLOT           = var.media_slot == null ? "" : var.media_slot
    SEED_URL             = var.seed_url == null ? "" : var.seed_url
    SEED_SLOT            = var.seed_slot == null ? "" : var.seed_slot
  }
}
