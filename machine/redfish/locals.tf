# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

locals {
  script = "${path.module}/files/redfish.py"

  # Environment, not argv: keeps the password out of process listings and logs
  env_base = {
    REDFISH_URL                 = var.endpoint
    REDFISH_USERNAME            = var.username
    REDFISH_INSECURE            = tostring(var.insecure_tls)
    REDFISH_SYSTEM              = var.system_id == null ? "" : var.system_id
    REDFISH_BOOT_MODE           = var.boot_mode == null ? "" : var.boot_mode
    REDFISH_RESET               = var.reset_type
    REDFISH_TIMEOUT             = tostring(var.wait_timeout)
    REDFISH_HTTP_TIMEOUT        = tostring(var.request_timeout)
    REDFISH_WAIT_HOST           = var.wait_for_host == null ? "" : var.wait_for_host
    REDFISH_PHONE_HOME          = var.phone_home_url == null ? "" : var.phone_home_url
    REDFISH_PHONE_HOME_HOSTNAME = var.phone_home_hostname == null ? "" : var.phone_home_hostname
    REDFISH_FORCE_INSTALL       = tostring(var.force_install)
    REDFISH_EJECT               = tostring(var.eject_after_install)
    REDFISH_BOOT_RESTORE_DELAY  = tostring(var.boot_restore_delay)
    MEDIA_URL                   = var.media_url
    MEDIA_SLOT                  = var.media_slot == null ? "" : var.media_slot
    SEED_URL                    = var.seed_url == null ? "" : var.seed_url
    SEED_SLOT                   = var.seed_slot == null ? "" : var.seed_slot
  }

  env = merge(local.env_base, { REDFISH_PASSWORD = var.password })

  # wait needs no BMC password. Without it Terraform shows the output (a sensitive value
  # in the environment suppresses all of it), so ignored phone-homes are visible.
  wait_env = local.env_base
}
