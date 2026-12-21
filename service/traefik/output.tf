# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

output "container_name" {
  description = "Name of the Traefik container."
  value       = module.traefik.name
}

output "unsupported" {
  description = "Settings the chosen container backend ignores, such as restart and log rotation on apple."
  value       = module.traefik.unsupported
}
