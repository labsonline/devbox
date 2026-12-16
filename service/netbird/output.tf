# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

output "management_url" {
  value = local.url
}

output "dashboard_url" {
  value      = "http://localhost:8080"
  depends_on = [docker_container.dashboard]
}

output "network_name" {
  value = local.network
}

output "trusted_proxy" {
  description = "Address Traefik must use on the NetBird network."
  value       = local.trusted_proxy
}
