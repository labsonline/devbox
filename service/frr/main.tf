# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

resource "docker_image" "frr" {
  name = "quay.io/frrouting/frr:${var.image_tag}"
}

resource "docker_container" "frr" {
  name         = "frr"
  image        = docker_image.frr.image_id
  network_mode = "host"
  restart      = "unless-stopped"

  # No `user`: FRR starts as root and drops to frr (100:101) itself
  group_add     = ["101", "102"]
  security_opts = ["no-new-privileges:true"]

  capabilities {
    drop = ["ALL"]
    add = [
      "CAP_NET_ADMIN", "CAP_NET_RAW", "CAP_NET_BIND_SERVICE",
      "CAP_SYS_ADMIN", "CAP_SETUID", "CAP_SETGID", "CAP_KILL",
    ]
  }

  upload {
    file    = "/etc/frr/frr.conf"
    content = local.config
  }

  upload {
    file    = "/etc/frr/daemons"
    content = local.daemons
  }

  log_driver = "json-file"
  log_opts   = { "max-size" = "500m", "max-file" = "2" }

  healthcheck {
    test         = ["CMD", "vtysh", "-c", "show bgp summary json"]
    start_period = "10s"
    interval     = "30s"
    timeout      = "5s"
    retries      = 3
  }

  wait         = true
  wait_timeout = 120

  tmpfs = { for dir in ["/var/run/frr", "/var/lib/frr", "/var/tmp/frr"] : dir => "uid=100,gid=101,mode=2775" }
}
