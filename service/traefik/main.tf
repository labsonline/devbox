# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

resource "docker_image" "this" {
  name = "traefik:${var.image_tag}"
}

resource "docker_container" "this" {
  name          = "traefik"
  image         = docker_image.this.image_id
  restart       = "unless-stopped"
  user          = "65532:65532"
  group_add     = [var.docker_gid]
  command       = local.command
  security_opts = ["no-new-privileges:true", "label=disable"]
  sysctls       = { "net.ipv4.ip_unprivileged_port_start" = "0" }

  capabilities { drop = ["ALL"] }


  networks_advanced {
    name    = var.kms_network
    aliases = ["kms.${var.domain_name}"]
  }

  ports {
    internal = 80
    external = 80
  }

  ports {
    internal = 443
    external = 443
  }

  # Cosmian: REST with client certificate, and KMIP.
  ports {
    internal = 9998
    external = 9998
  }

  ports {
    internal = 5696
    external = 5696
  }

  # Cosmian authentication server admin API: this host only.
  ports {
    ip       = "127.0.0.1"
    internal = 8443
    external = 8443
  }

  volumes {
    host_path      = "/var/run/docker.sock"
    container_path = "/var/run/docker.sock"
    read_only      = true
  }

  upload {
    file    = "/etc/traefik/dynamic/tls.yml"
    content = local.dynamic_config
  }

  upload {
    file    = local.tls_files.certFile
    content = var.certificate.cert
  }

  upload {
    file    = local.tls_files.keyFile
    content = var.certificate.key
  }

  upload {
    file    = "${local.cert_dir}/kms-ca.crt"
    content = var.kms_ca
  }

  dynamic "networks_advanced" {
    for_each = var.netbird_network == null ? [] : [var.netbird_network]
    content {
      name         = networks_advanced.value
      ipv4_address = var.netbird_address
      aliases      = ["vpn.${var.domain_name}"]
    }
  }

  log_driver = "json-file"
  log_opts   = { "max-size" = "500m", "max-file" = "2" }

  healthcheck {
    test         = ["CMD", "traefik", "healthcheck", "--ping"]
    start_period = "10s"
    interval     = "10s"
    timeout      = "5s"
    retries      = 3
  }

  wait         = true
  wait_timeout = 120
}
