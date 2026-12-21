# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

output "name" {
  value = var.name

  depends_on = [docker_container.this, terraform_data.apple]
}

output "id" {
  value = local.docker ? docker_container.this[0].id : var.name
}

output "exit_code" {
  value = local.docker ? docker_container.this[0].exit_code : 0
}

output "unsupported" {
  description = "Settings the apple backend dropped (always empty on docker)."
  value       = local.docker ? [] : local.unsupported
}
