# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

# Holds the password hash and SSH keys: 0600, and the content is sensitive in state.
resource "local_sensitive_file" "user_data" {
  filename             = "${var.output_dir}/user-data"
  content              = local.user_data
  file_permission      = "0600"
  directory_permission = "0700"

  lifecycle {
    precondition {
      condition     = !local.is_autoinstall || var.install_disk != null
      error_message = "install_disk is required when mode is \"autoinstall\"."
    }
    precondition {
      condition     = local.is_autoinstall || (var.data_disk == null && var.kernel_flavor == null && var.install_disk == null)
      error_message = "install_disk, data_disk and kernel_flavor apply to mode \"autoinstall\" only."
    }
  }
}

resource "local_file" "meta_data" {
  filename             = "${var.output_dir}/meta-data"
  content              = local.meta_data
  file_permission      = "0644"
  directory_permission = "0700"
}

# Sensitive and 0600 because it may carry Wi-Fi passwords.
resource "local_sensitive_file" "network_config" {
  count = local.has_network ? 1 : 0

  filename             = "${var.output_dir}/network-config"
  content              = local.network_config
  file_permission      = "0600"
  directory_permission = "0700"

  lifecycle {
    precondition {
      condition     = var.network_config == null || length(var.network_devices) == 0
      error_message = "Set either network_config or network_devices, not both."
    }
  }
}

resource "terraform_data" "iso" {
  depends_on = [local_sensitive_file.user_data, local_file.meta_data, local_sensitive_file.network_config]

  count = var.build_iso ? 1 : 0

  triggers_replace = [local.instance_id, sha256(local.meta_data), local.iso_path]
  input            = local.iso_path

  provisioner "local-exec" {
    interpreter = ["/usr/bin/env", "bash"]
    command     = "${path.module}/files/build-iso.sh"
    environment = {
      SEED_DIR = var.output_dir
      SEED_ISO = local.iso_path
    }
  }
}
