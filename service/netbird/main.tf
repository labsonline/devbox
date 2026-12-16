# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

resource "docker_image" "setup" {
  name         = "busybox:1.38.0"
  keep_locally = true
}

resource "docker_image" "server" {
  name = "netbirdio/netbird-server:${var.server_image_tag}"
}

resource "docker_image" "dashboard" {
  name = "netbirdio/dashboard:${var.dashboard_image_tag}"
}

resource "docker_network" "this" {
  count = data.external.network.result.create == "true" ? 1 : 0
  name  = var.network_name

  ipam_config {
    subnet  = var.subnet
    gateway = cidrhost(var.subnet, 1)
  }

  labels {
    label = var.network_label
    value = "managed"
  }

  lifecycle {
    # The daemon may add an IPv6 pool, which reads as drift and forces replacement
    ignore_changes = [ipv6, ipam_config]
  }
}

resource "docker_volume" "data" {
  name = "netbird-data"

  lifecycle {
    prevent_destroy = true # peers, users and setup keys
  }
}

resource "docker_container" "setup" {
  name         = "netbird-setup"
  image        = docker_image.setup.image_id
  network_mode = "none"
  must_run     = false
  attach       = true
  command      = ["sh", "-ec", "chown -R 65532:65532 /data && chmod 755 /data"]

  volumes {
    volume_name    = docker_volume.data.name
    container_path = "/data"
  }

  lifecycle {
    postcondition {
      condition     = self.exit_code == 0
      error_message = "volume ownership setup failed"
    }
  }
}

resource "docker_container" "server" {
  depends_on = [docker_container.setup]

  name          = "netbird"
  image         = docker_image.server.image_id
  restart       = "unless-stopped"
  user          = "65532:65532"
  security_opts = ["no-new-privileges:true"]
  command       = ["--config", "/etc/netbird/config.yaml"]

  capabilities { drop = ["ALL"] }
  networks_advanced { name = local.network }

  ports {
    internal = var.stun_port
    external = var.stun_port
    protocol = "udp"
  }

  volumes {
    volume_name    = docker_volume.data.name
    container_path = "/var/lib/netbird"
  }

  upload {
    file    = "/etc/netbird/config.yaml"
    content = local.config
  }

  dynamic "labels" {
    for_each = local.server_labels
    content {
      label = labels.key
      value = labels.value
    }
  }

  log_driver = "json-file"
  log_opts   = { "max-size" = "500m", "max-file" = "2" }

  healthcheck {
    test         = ["CMD", "bash", "-c", "exec 3<>/dev/tcp/127.0.0.1/9090 && printf 'GET /metrics HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n' >&3 && head -1 <&3 | grep -q 200"]
    start_period = "10s"
    interval     = "10s"
    timeout      = "5s"
    retries      = 3
  }

  wait         = true
  wait_timeout = 120
}

resource "docker_container" "dashboard" {
  name          = "dashboard"
  image         = docker_image.dashboard.image_id
  restart       = "unless-stopped"
  security_opts = ["no-new-privileges:true"]
  env           = [for k, v in local.dashboard_env : "${k}=${v}"]

  # No `user`: supervisord in this image requires root
  capabilities {
    drop = ["ALL"]
    add = [
      "CAP_CHOWN", "CAP_DAC_OVERRIDE",
      "CAP_SETGID", "CAP_SETUID",
      "CAP_NET_BIND_SERVICE",
    ]
  }

  networks_advanced { name = local.network }

  ports {
    internal = 80
    external = 8080
  }

  dynamic "labels" {
    for_each = local.dashboard_labels
    content {
      label = labels.key
      value = labels.value
    }
  }

  log_driver = "json-file"
  log_opts   = { "max-size" = "500m", "max-file" = "2" }

  healthcheck {
    test         = ["CMD", "curl", "-fs", "http://127.0.0.1:80/"]
    start_period = "10s"
    interval     = "10s"
    timeout      = "5s"
    retries      = 3
  }

  wait         = true
  wait_timeout = 120
}
