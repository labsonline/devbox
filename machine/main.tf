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
      condition     = alltrue([for name in keys(var.network_policy) : contains(keys(var.network_devices), name)])
      error_message = "network_policy keys must name devices in network_devices."
    }
    precondition {
      condition     = !local.is_autoinstall || var.install_disk != null
      error_message = "install_disk is required when mode is \"autoinstall\"."
    }
    # Checked here, not in the variable: a validation may reference another variable only from Terraform 1.9.
    precondition {
      condition     = var.data_disk == null || var.data_disk != var.install_disk
      error_message = "data_disk must not be the install_disk."
    }
    precondition {
      condition     = local.is_autoinstall || (var.kernel_flavor == null && var.install_disk == null)
      error_message = "install_disk and kernel_flavor apply to mode \"autoinstall\" only."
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

# Removes the seed when seed_format is cleared, the path changes or the module is destroyed. It is separate from
# the build so that a rebuild keeps the old file until build-seed.sh replaces it.
resource "terraform_data" "seed_cleanup" {
  count = var.seed_format == null ? 0 : 1

  triggers_replace = [local.seed_path]
  input            = local.seed_path

  provisioner "local-exec" {
    when        = destroy
    interpreter = ["/usr/bin/env", "bash", "-c"]
    command     = "rm -f -- \"$SEED_FILE\""
    environment = {
      SEED_FILE = self.input
    }
  }
}

resource "terraform_data" "seed" {
  depends_on = [local_sensitive_file.user_data, local_file.meta_data, local_sensitive_file.network_config, terraform_data.seed_cleanup]

  count = var.seed_format == null ? 0 : 1

  triggers_replace = [local.instance_id, sha256(local.meta_data), local.seed_path, filesha256("${path.module}/files/build-seed.sh")]
  input            = local.seed_path

  provisioner "local-exec" {
    interpreter = ["/usr/bin/env", "bash"]
    command     = "${path.module}/files/build-seed.sh"
    environment = {
      SEED_DIR    = var.output_dir
      SEED_FILE   = local.seed_path
      SEED_FORMAT = var.seed_format
    }
  }
}
