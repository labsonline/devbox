# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

locals {
  is_nethsm     = var.hsm_backend == "nethsm"
  kms           = var.kms_enabled
  deploy_nethsm = var.deploy_nethsm
  needs_network = local.kms || local.deploy_nethsm

  # The nethsm object is sensitive as a whole; only these fields are not secret.
  nethsm_address  = local.deploy_nethsm ? coalesce(try(nonsensitive(var.nethsm.address), null), "nethsm:8443") : try(nonsensitive(var.nethsm.address), null)
  nethsm_username = try(nonsensitive(var.nethsm.operator_username), "operator")
  nethsm_insecure = try(nonsensitive(var.nethsm.insecure), false)
  nethsm_pins     = try(nonsensitive(var.nethsm.sha256_fingerprints), [])
  nethsm_kek      = try(nonsensitive(var.nethsm.kek), null)
  nethsm_kek_wrap = try(nonsensitive(var.nethsm.kek_wrap_alg), null)
  nethsm_hostport = local.deploy_nethsm ? "127.0.0.1:${var.nethsm_port}" : null
  hsm_model       = local.is_nethsm ? "other" : "softhsm2"
  image_name      = "cosmian-kms-${local.is_nethsm ? "nethsm" : "softhsm"}:${var.cosmian_image_tag}"
  volume_prefix   = local.is_nethsm ? "cosmian-nethsm" : "cosmian"
  kek_enabled     = !local.is_nethsm || local.nethsm_kek != null
  nethsm_pkcs11_conf = local.is_nethsm && local.nethsm_address != null ? templatefile("${path.module}/files/p11nethsm.conf.tftpl", {
    username     = local.nethsm_username
    address      = local.nethsm_address
    insecure     = local.nethsm_insecure
    fingerprints = local.nethsm_pins
  }) : null

  certs = local.kms ? {
    "ca.pem"     = var.tls.ca
    "server.pem" = var.tls.server_cert
    "server.key" = var.tls.server_key
    "client.pem" = var.tls.client_cert
    "client.key" = var.tls.client_key
  } : {}

  # Reading the resource's name makes containers wait for a created network.
  network = try(module.network[0].name, var.network_name)

  kms_config = templatefile("${path.module}/files/kms.toml.tftpl", {
    public_url  = var.domain_name == null ? null : "https://kms.${var.domain_name}"
    hsm_model   = local.hsm_model
    kek_enabled = local.kek_enabled
    # Only an RSA key on the NetHSM wraps with a chosen algorithm; the SoftHSM2 key is AES.
    kek_wrap_algorithm = local.nethsm_kek_wrap
  })

  # SoftHSM2 keeps its token in a volume; the NetHSM holds its own state.
  volumes = !local.kms ? {} : merge(
    {
      pki   = "/pki"
      state = "/state"
      db    = "/var/lib/cosmian-kms"
    },
    local.is_nethsm ? {} : { tokens = "/var/lib/softhsm/tokens" },
  )

  kms_env = concat(
    ["PKI_P12_PASSWORD=${var.p12_password == null ? "" : var.p12_password}"],
    local.is_nethsm ? concat(
      ["NETHSM_OPERATOR_PASSPHRASE=${try(var.nethsm.operator_passphrase, "")}"],
      local.nethsm_kek == null ? [] : ["COSMIAN_KEK=${local.nethsm_kek}"],
    ) : var.token_pin == null ? [] : ["TOKEN_PIN=${var.token_pin}"],
  )

  # No ports are published: Traefik is the only way in from the host.
  # Client certificates must reach Cosmian, so these pass TLS through.
  tcp_routes = {
    cosmian-mtls = { entrypoint = "kms-mtls", port = 9998 }
    cosmian-kmip = { entrypoint = "kmip", port = 5696 }
    cosmian-auth = { entrypoint = "kms-auth", port = 8443 }
  }

  tcp_labels = {
    for name, route in local.tcp_routes : name => {
      "traefik.enable"                                        = "true"
      "traefik.docker.network"                                = local.network
      "traefik.tcp.routers.${name}.rule"                      = "HostSNI(`*`)"
      "traefik.tcp.routers.${name}.entrypoints"               = route.entrypoint
      "traefik.tcp.routers.${name}.tls.passthrough"           = "true"
      "traefik.tcp.routers.${name}.service"                   = name
      "traefik.tcp.services.${name}.loadbalancer.server.port" = tostring(route.port)
    }
  }

  auth_labels = local.tcp_labels["cosmian-auth"]

  # Port 443: the web UI and REST API, TLS terminated by Traefik.
  http_labels = var.domain_name == null ? {} : {
    "traefik.http.routers.cosmian.rule"                           = "Host(`kms.${var.domain_name}`)"
    "traefik.http.routers.cosmian.entrypoints"                    = "websecure"
    "traefik.http.routers.cosmian.tls"                            = "true"
    "traefik.http.services.cosmian.loadbalancer.server.port"      = "9998"
    "traefik.http.services.cosmian.loadbalancer.server.scheme"    = "https"
    "traefik.http.services.cosmian.loadbalancer.serverstransport" = "cosmian@file"
  }

  # Port 443: the NetHSM test instance, TLS terminated by Traefik. Its own certificate is
  # self-signed, so the nethsm@file transport does not verify it.
  nethsm_exposed = var.expose_nethsm && local.deploy_nethsm && var.domain_name != null
  nethsm_labels = local.nethsm_exposed ? {
    "traefik.enable"                                             = "true"
    "traefik.docker.network"                                     = local.network
    "traefik.http.routers.nethsm.rule"                           = "Host(`nethsm.${var.domain_name}`)"
    "traefik.http.routers.nethsm.entrypoints"                    = "websecure"
    "traefik.http.routers.nethsm.tls"                            = "true"
    "traefik.http.services.nethsm.loadbalancer.server.port"      = "8443"
    "traefik.http.services.nethsm.loadbalancer.server.scheme"    = "https"
    "traefik.http.services.nethsm.loadbalancer.serverstransport" = "nethsm@file"
  } : {}

  traefik_labels = merge(local.tcp_labels["cosmian-mtls"], local.tcp_labels["cosmian-kmip"], local.http_labels)

  # Cosmian authentication server
  auth_files = {
    "auth_verifier.toml" = <<-TOML
      host_name = "0.0.0.0"
      host_port = 8443

      [tls_params]
      server_private_key = "/etc/cosmian/server.key"
      server_certificate = "/etc/cosmian/server.pem"
      server_ca_chain    = "/etc/cosmian/ca.pem"

      [session_jwt_params]
      jwt_ec_private_key = "/etc/cosmian/jwt.key"
      jwt_ec_public_key  = "/etc/cosmian/jwt.pub"

      [database_params]
      backend        = "sqlite"
      connection_url = "sqlite:///data/auth.db"
    TOML
    "ca.pem"             = try(var.tls.ca, "")
    "server.pem"         = try(var.tls.auth_cert, "")
    "server.key"         = try(var.tls.auth_key, "")
    "jwt.key"            = try(tls_private_key.session[0].private_key_pem_pkcs8, "")
    "jwt.pub"            = try(tls_private_key.session[0].public_key_pem, "")
  }
}
