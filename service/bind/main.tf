# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

resource "docker_image" "bind" {
  name = "ubuntu/bind9:${var.image_tag}"
}

# The pulled image above stays as is; this one adds the HSM libraries and replaces it only
# when dnssec_hsm is set.
resource "docker_image" "bind_hsm" {
  count = local.hsm ? 1 : 0

  name     = "bind9-nethsm:${var.image_tag}"
  platform = "linux/amd64"

  build {
    context  = "${path.module}/files/hsm"
    platform = "linux/amd64"
    build_args = {
      BIND_IMAGE_TAG = var.image_tag
      UBUNTU_TAG     = var.hsm_ubuntu_tag
    }
  }

  triggers = {
    dockerfile = filesha256("${path.module}/files/hsm/Dockerfile")
  }
}

resource "docker_image" "setup" {
  name         = "busybox:1.38.0"
  keep_locally = true
}

resource "docker_volume" "zones" {
  name = "bind-zones"
  lifecycle { prevent_destroy = true }
}

# Seeds the zone only when it is missing, so a re-apply never wipes records
resource "docker_container" "setup" {
  name         = "bind-setup"
  image        = docker_image.setup.image_id
  network_mode = "none"
  must_run     = false
  attach       = true

  command = ["sh", "-ec", <<-EOT
    [ -e /zones/db.${var.zone} ] || cp /seed/db.zone /zones/db.${var.zone}
    chown -R 584792:584792 /zones
  EOT
  ]

  volumes {
    volume_name    = docker_volume.zones.name
    container_path = "/zones"
  }

  upload {
    file    = "/seed/db.zone"
    content = local.zone_seed
  }

  lifecycle {
    postcondition {
      condition     = self.exit_code == 0
      error_message = "zone seeding failed"
    }
  }
}

resource "docker_container" "bind" {
  depends_on = [docker_container.setup]

  name          = "bind"
  image         = local.hsm ? docker_image.bind_hsm[0].image_id : docker_image.bind.image_id
  platform      = local.hsm ? "linux/amd64" : null
  env           = local.hsm ? ["NETHSM_OPERATOR_PASSPHRASE=${var.dnssec_hsm.nethsm.operator_passphrase}", "NETHSM_ADMIN_PASSPHRASE=${var.dnssec_hsm.nethsm.administrator_passphrase}"] : null
  network_mode  = var.network_mode
  sysctls       = local.bridge ? { "net.ipv4.ip_unprivileged_port_start" = "53" } : null
  restart       = "unless-stopped"
  user          = "584792:584792"
  security_opts = ["no-new-privileges:true"]

  capabilities { drop = ["ALL"] }


  dynamic "ports" {
    for_each = local.bridge ? ["udp", "tcp"] : []
    content {
      internal = 53
      external = 53
      protocol = ports.value
      ip       = var.publish_address
    }
  }

  volumes {
    volume_name    = docker_volume.zones.name
    container_path = "/var/cache/bind"
  }

  dynamic "upload" {
    for_each = toset(["named.conf", "named.conf.options", "named.conf.keys", "named.conf.dnssec", "named.conf.local", "rndc.key"])
    content {
      file    = "/etc/bind/${upload.key}"
      content = local.config[upload.key]
    }
  }

  dynamic "upload" {
    for_each = nonsensitive(toset(keys(local.hsm_config)))
    content {
      file    = upload.key == "p11nethsm.conf" ? "/etc/nitrokey/p11nethsm.conf" : "/etc/bind/${upload.key}"
      content = local.hsm_config[upload.key]
    }
  }

  healthcheck {
    test         = ["CMD", "rndc", "status"]
    start_period = "10s"
    interval     = "30s"
    timeout      = "5s"
    retries      = 3
  }

  wait         = true
  wait_timeout = 120
}
