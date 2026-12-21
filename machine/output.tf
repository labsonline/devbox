# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

output "user_data_path" {
  value = local_sensitive_file.user_data.filename
}

output "meta_data_path" {
  value = local_file.meta_data.filename
}

output "network_config_path" {
  description = "null when no network configuration is set."
  value       = one(local_sensitive_file.network_config[*].filename)
}

output "instance_id" {
  value = local.instance_id
}

output "seed_path" {
  description = "null unless seed_format is set. Attach seed.iso to a VM, mount seed.img as a floppy on a BMC, or serve the three files over HTTP for Redfish installs."
  value       = one(terraform_data.seed[*].output)
}
