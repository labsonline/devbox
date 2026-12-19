# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

output "container_name" {
  value = one(docker_container.kms[*].name)
}

output "network_name" {
  value = local.network
}

output "server_url" {
  value = local.kms && var.domain_name != null ? "https://kms.${var.domain_name}" : null
}

output "api_url" {
  description = "KMS REST and KMIP-over-HTTPS endpoint on the Docker host."
  value       = local.kms ? "https://localhost:9998" : null
  depends_on  = [docker_container.kms]
}

output "auth_url" {
  description = "Authentication server admin API, on the Docker host only."
  value       = local.kms ? "https://localhost:8443" : null
  depends_on  = [docker_container.auth]
}

output "nethsm" {
  description = "The test instance, for services that use a NetHSM (bind, netbird). null unless deploy_nethsm. address is reachable on the cosmian network, host_address from the Docker host; both serve a self-signed certificate."
  value = local.deploy_nethsm ? {
    address           = local.nethsm_address
    host_address      = local.nethsm_hostport
    operator_username = local.nethsm_username
  } : null
  depends_on = [docker_container.nethsm_provisioner]
}
