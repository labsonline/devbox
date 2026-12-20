# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

resource "terraform_data" "install" {
  triggers_replace = [var.reinstall_token]

  lifecycle {
    precondition {
      condition     = var.phone_home_url == null || var.wait_for_host == null
      error_message = "Set phone_home_url or wait_for_host, not both: they are two different install-finished signals and the module does not race them."
    }
    precondition {
      condition     = var.phone_home_url == null || var.phone_home_hostname != null
      error_message = "phone_home_hostname is required with phone_home_url: the listener has no other way to tell the guest from anything else that can reach it."
    }
  }

  provisioner "local-exec" {
    interpreter = ["/usr/bin/env", "bash", "-c"]
    command     = "uv run --script \"$REDFISH_SCRIPT\" install"
    environment = local.env
  }

  provisioner "local-exec" {
    interpreter = ["/usr/bin/env", "bash", "-c"]
    command     = "uv run --script \"$REDFISH_SCRIPT\" wait"
    environment = local.wait_env
  }

  # No-op unless eject_after_install is set. Runs after the SSH wait, once the
  # installer no longer needs the media.
  provisioner "local-exec" {
    interpreter = ["/usr/bin/env", "bash", "-c"]
    command     = "uv run --script \"$REDFISH_SCRIPT\" eject"
    environment = local.env
  }
}

check "endpoint_uses_tls" {
  assert {
    condition     = startswith(var.endpoint, "https://")
    error_message = "endpoint is plain http: the BMC credentials cross the network in clear text."
  }
}

check "phone_home_path_is_unguessable" {
  assert {
    condition     = var.phone_home_url == null || try(length(regex("[^/]+$", var.phone_home_url)) >= 16, false)
    error_message = "The last path segment of phone_home_url is shorter than 16 characters. The listener is unauthenticated, so use an unguessable token."
  }
}
