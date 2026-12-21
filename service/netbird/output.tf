# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

output "management_url" {
  value = local.url
}

output "dashboard_url" {
  value      = local.url
  depends_on = [module.dashboard]
}

output "network_name" {
  value = local.network
}

output "trusted_proxy" {
  description = "Address Traefik must use on the NetBird network."
  value       = local.trusted_proxy
}

output "traefik_routes" {
  description = "Traefik labels and the container that serves them, for Traefik's file provider on the apple container backend."
  value = {
    netbird   = { address = "netbird", labels = local.server_labels }
    dashboard = { address = "dashboard", labels = local.dashboard_labels }
  }
}

output "unsupported" {
  description = "Settings the chosen container backend ignores, such as restart and no-new-privileges on apple."
  value = distinct(concat(
    module.server.unsupported,
    module.dashboard.unsupported,
    try(module.hsm_init[0].unsupported, []),
  ))
}
