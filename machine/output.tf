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

output "iso_path" {
  description = "null unless build_iso is true. Attach it to the VM, or serve the three files over HTTP for Redfish installs."
  value       = one(terraform_data.iso[*].output)
}
