# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

locals {
  network = try(docker_network.this[0].name, var.network_name)

  hsm = nonsensitive(var.nethsm != null)

  # Not secrets; the object is sensitive as a whole.
  hsm_address  = try(nonsensitive(var.nethsm.address), null)
  hsm_insecure = try(nonsensitive(var.nethsm.insecure), false)
  hsm_user     = try(nonsensitive(var.nethsm.operator_username), null)
  hsm_admin    = try(nonsensitive(var.nethsm.administrator_username), null)
  hsm_key_id   = try(nonsensitive(var.nethsm.key_id), null)
  hsm_ca       = try(var.nethsm.ca_cert, null)

  # A Linux Docker host has no host.docker.internal unless it is mapped.
  hsm_hosts = try(startswith(local.hsm_address, "host.docker.internal"), false) ? ["host.docker.internal:host-gateway"] : []

  hsm_env = local.hsm ? [
    "NETHSM_URL=${local.hsm_address}",
    "NETHSM_INSECURE=${local.hsm_insecure}",
    "NETHSM_KEY_ID=${local.hsm_key_id}",
    "NETHSM_OPERATOR_USERNAME=${local.hsm_user}",
    "NETHSM_OPERATOR_PASSPHRASE=${var.nethsm.operator_passphrase}",
  ] : []

  host          = "vpn.${var.domain_name}"
  url           = "https://${local.host}"
  trusted_proxy = cidrhost(var.subnet, 10)

  config = templatefile("${path.module}/files/config.yaml.tftpl", {
    url            = local.url
    stun_port      = var.stun_port
    trusted_proxy  = local.trusted_proxy
    auth_secret    = var.auth_secret
    encryption_key = local.hsm ? "@ENCRYPTION_KEY@" : var.encryption_key
  })

  dashboard_env = {
    NETBIRD_MGMT_API_ENDPOINT      = local.url
    NETBIRD_MGMT_GRPC_API_ENDPOINT = local.url
    AUTH_AUDIENCE                  = "netbird-dashboard"
    AUTH_CLIENT_ID                 = "netbird-dashboard"
    AUTH_CLIENT_SECRET             = ""
    AUTH_AUTHORITY                 = "${local.url}/oauth2"
    USE_AUTH0                      = "false"
    AUTH_SUPPORTED_SCOPES          = "openid profile email groups"
    AUTH_REDIRECT_URI              = "/nb-auth"
    AUTH_SILENT_REDIRECT_URI       = "/nb-silent-auth"
    NGINX_SSL_PORT                 = "443"
    LETSENCRYPT_DOMAIN             = "none"
  }

  common_labels = {
    "traefik.enable"         = "true"
    "traefik.docker.network" = local.network
  }

  server_labels = merge(local.common_labels, {
    "traefik.http.services.netbird-server.loadbalancer.server.port"       = "80"
    "traefik.http.services.netbird-server-h2c.loadbalancer.server.port"   = "80"
    "traefik.http.services.netbird-server-h2c.loadbalancer.server.scheme" = "h2c"
    }, [
    for name, r in local.routers : {
      "traefik.http.routers.${name}.rule"        = "Host(`${local.host}`) && (${join(" || ", [for p in r.paths : "PathPrefix(`${p}`)"])})"
      "traefik.http.routers.${name}.entrypoints" = "websecure"
      "traefik.http.routers.${name}.tls"         = "true"
      "traefik.http.routers.${name}.service"     = r.service
      "traefik.http.routers.${name}.priority"    = "100"
    }
  ]...)

  dashboard_labels = merge(local.common_labels, {
    "traefik.http.routers.netbird-dashboard.rule"                      = "Host(`${local.host}`)"
    "traefik.http.routers.netbird-dashboard.entrypoints"               = "websecure"
    "traefik.http.routers.netbird-dashboard.tls"                       = "true"
    "traefik.http.routers.netbird-dashboard.service"                   = "netbird-dashboard"
    "traefik.http.routers.netbird-dashboard.priority"                  = "1"
    "traefik.http.services.netbird-dashboard.loadbalancer.server.port" = "80"
  })

  grpc_paths    = ["/signalexchange.SignalExchange/", "/management.ManagementService/", "/management.ProxyService/"]
  backend_paths = ["/relay", "/ws-proxy/", "/api", "/oauth2"]

  routers = {
    netbird-grpc    = { paths = local.grpc_paths, service = "netbird-server-h2c" }
    netbird-backend = { paths = local.backend_paths, service = "netbird-server" }
  }
}
