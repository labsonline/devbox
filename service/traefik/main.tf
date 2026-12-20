# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

module "image" {
  source = "../../container/image"

  backend = var.container_backend
  name    = "traefik:${var.image_tag}"
}

module "traefik" {
  source = "../../container/run"

  backend = var.container_backend
  name    = "traefik"
  image   = module.image.image_id
  restart = "unless-stopped"
  command = local.command

  # Apple's container has no sysctl to let a non-root user bind ports 80 and 443, no Docker
  # socket and no supplementary groups: Traefik runs as root there with only the capability to
  # bind, and routes come from the generated file-provider config instead of Docker labels.
  user          = local.apple ? "0:0" : "65532:65532"
  group_add     = local.apple ? null : [var.docker_gid]
  security_opts = local.apple ? null : ["no-new-privileges:true", "label=disable"]
  sysctls       = local.apple ? null : { "net.ipv4.ip_unprivileged_port_start" = "0" }

  capabilities = {
    drop = ["ALL"]
    add  = local.apple ? ["CAP_NET_BIND_SERVICE"] : null
  }

  networks = concat(
    [{ name = var.kms_network, aliases = ["kms.${var.domain_name}"] }],
    var.netbird_network == null ? [] : [{
      name         = var.netbird_network
      ipv4_address = var.netbird_address
      aliases      = ["vpn.${var.domain_name}"]
    }],
  )

  ports = [
    { internal = 80, external = var.http_port },
    { internal = 443, external = var.https_port },
    # Cosmian: REST with client certificate, and KMIP.
    { internal = 9998, external = 9998 },
    { internal = 5696, external = 5696 },
    # Cosmian authentication server admin API: this host only.
    { ip = "127.0.0.1", internal = 8443, external = 8443 },
  ]

  volumes = local.apple ? [] : [{
    host_path      = "/var/run/docker.sock"
    container_path = "/var/run/docker.sock"
    read_only      = true
  }]

  uploads = concat(
    [
      { file = "/etc/traefik/dynamic/tls.yml", content = local.dynamic_config },
      { file = local.tls_files.certFile, content = var.certificate.cert },
      { file = local.tls_files.keyFile, content = var.certificate.key },
      { file = "${local.cert_dir}/kms-ca.crt", content = var.kms_ca },
    ],
    local.apple ? [{ file = "/etc/traefik/dynamic/routes.yml", content = local.routes_config }] : [],
  )

  log_driver = "json-file"
  log_opts   = { "max-size" = "500m", "max-file" = "2" }

  healthcheck = {
    test         = ["CMD", "traefik", "healthcheck", "--ping"]
    start_period = "10s"
    interval     = "10s"
    timeout      = "5s"
    retries      = 3
  }

  wait         = true
  wait_timeout = 120
}
