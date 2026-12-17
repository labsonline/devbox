# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

output "container_name" {
  value = docker_container.kms.name
}

output "network_name" {
  value = local.network
}

output "server_url" {
  value = var.domain_name == null ? null : "https://kms.${var.domain_name}"
}

output "api_url" {
  description = "KMS REST and KMIP-over-HTTPS endpoint on the Docker host."
  value       = "https://localhost:9998"
  depends_on  = [docker_container.kms]
}

output "auth_url" {
  description = "Authentication server admin API, on the Docker host only."
  value       = "https://localhost:8443"
  depends_on  = [docker_container.auth]
}
