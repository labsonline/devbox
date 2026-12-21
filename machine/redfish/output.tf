# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

output "reinstall_token" {
  description = "Token of the install that ran. local-exec cannot return values, so run `redfish.py discover` to inspect systems and slots."
  value       = terraform_data.install.triggers_replace[0]
}

output "install_id" {
  description = "Changes whenever an install ran. Use it in depends_on or triggers of modules that need the installed host."
  value       = terraform_data.install.id
}
