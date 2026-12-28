# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

output "container_name" {
  value = one(module.kms[*].name)
}

output "unsupported" {
  description = "Settings the container backend cannot honour (empty on Docker); see the container/run module."
  value = distinct(concat(
    try(module.kms[0].unsupported, []),
    try(module.auth[0].unsupported, []),
    try(module.auth_setup[0].unsupported, []),
    try(module.nethsm[0].unsupported, []),
    try(module.nethsm_provisioner[0].unsupported, []),
  ))
}

output "network_name" {
  value = local.network
}

output "server_url" {
  value = local.kms && var.domain_name != null ? "https://kms.${var.domain_name}" : null
}

output "api_url" {
  description = "KMS REST and KMIP-over-HTTPS endpoint, on the host through Traefik's kms-mtls entrypoint (TLS passthrough; nothing is published by the KMS container itself)."
  value       = local.kms ? "https://localhost:9998" : null
  depends_on  = [module.kms]
}

output "auth_url" {
  description = "Authentication server admin API, on the host through Traefik's kms-auth entrypoint (TLS passthrough; nothing is published by the container itself)."
  value       = local.kms ? "https://localhost:8443" : null
  depends_on  = [module.auth]
}

output "nethsm" {
  description = "The test instance, for services that use a NetHSM (bind, netbird). null unless deploy_nethsm. address is reachable on the cosmian network, host_address from the Docker host; both serve a self-signed certificate. url is the Traefik route, null without expose_nethsm."
  value = local.deploy_nethsm ? {
    address           = local.nethsm_address
    host_address      = local.nethsm_hostport
    operator_username = local.nethsm_username
    url               = local.nethsm_exposed ? "https://nethsm.${var.domain_name}" : null
  } : null
  depends_on = [module.nethsm_provisioner]
}

output "traefik_routes" {
  description = "Traefik labels and the container that serves them, for Traefik's file provider on the apple container backend."
  value = {
    for k, v in {
      cosmian      = { address = "cosmian", labels = local.traefik_labels, enabled = local.kms }
      cosmian-auth = { address = "cosmian-auth", labels = local.auth_labels, enabled = local.kms }
      nethsm       = { address = "nethsm", labels = local.nethsm_labels, enabled = local.nethsm_exposed }
    } : k => { address = v.address, labels = v.labels } if v.enabled
  }
}
