# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

# Fails the plan when the TSIG grants and secrets disagree, which would otherwise show up
# as a template error or a key BIND cannot load.
resource "terraform_data" "checks" {
  lifecycle {
    precondition {
      condition     = length(setsubtract(keys(var.tsig_grants), nonsensitive(keys(var.tsig_secrets)))) == 0
      error_message = "every key in tsig_grants needs a secret in tsig_secrets."
    }
    precondition {
      condition     = length(setsubtract(nonsensitive(keys(var.tsig_secrets)), keys(var.tsig_grants))) == 0
      error_message = "tsig_secrets has a key that tsig_grants does not grant anything."
    }
    precondition {
      condition     = alltrue([for name in keys(var.static_ns) : length("${name}.${var.zone}") <= 253])
      error_message = "every static_ns name, with the zone appended, must be at most 253 characters."
    }
  }
}

module "bind_image" {
  source = "../../container/image"

  backend = var.container_backend
  name    = "ubuntu/bind9:${var.image_tag}"
}

# The pulled image above stays as is; this one adds the HSM libraries and replaces it only
# when dnssec_hsm is set.
module "bind_hsm_image" {
  count  = local.hsm ? 1 : 0
  source = "../../container/image"

  backend  = var.container_backend
  name     = "bind9-nethsm:${local.image_name}"
  platform = "linux/amd64"

  build = {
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

module "setup_image" {
  source = "../../container/image"

  backend      = var.container_backend
  name         = "busybox:1.38.0"
  keep_locally = true
}

module "zones_volume" {
  source = "../../container/volume"

  backend = var.container_backend
  name    = "bind-zones"
  owner   = "584792:584792" # the BIND user
}

# Seeds the zone only when it is missing, so a re-apply never wipes records
module "setup" {
  source     = "../../container/run"
  depends_on = [terraform_data.checks]

  backend        = var.container_backend
  name           = "bind-setup"
  image          = module.setup_image.image_id
  image_revision = module.setup_image.image_revision
  network_mode   = var.container_backend == "docker" ? "none" : null
  must_run       = false
  attach         = true

  command = ["sh", "-ec", <<-EOT
    [ -e /zones/db.${var.zone} ] || cp /seed/db.zone /zones/db.${var.zone}
    chown -R 584792:584792 /zones
  EOT
  ]

  volumes = [{ volume_name = module.zones_volume.name, container_path = "/zones" }]
  uploads = [{ file = "/seed/db.zone", content = local.zone_seed }]
}

module "bind" {
  source     = "../../container/run"
  depends_on = [module.setup]

  backend = var.container_backend
  name    = "bind"
  image   = local.hsm ? module.bind_hsm_image[0].image_id : module.bind_image.image_id
  # Apple keeps an image's reference when it is rebuilt or pulled again.
  image_revision = local.hsm ? module.bind_hsm_image[0].image_revision : module.bind_image.image_revision
  platform       = local.hsm ? "linux/amd64" : null
  env            = local.hsm ? ["NETHSM_OPERATOR_PASSPHRASE=${var.dnssec_hsm.nethsm.operator_passphrase}", "NETHSM_ADMIN_PASSPHRASE=${var.dnssec_hsm.nethsm.administrator_passphrase}"] : null

  # Apple's container has no host networking: it always publishes publish_port.
  network_mode  = var.container_backend == "docker" ? var.network_mode : null
  sysctls       = local.bridge && var.container_backend == "docker" ? { "net.ipv4.ip_unprivileged_port_start" = "53" } : null
  restart       = "unless-stopped"
  user          = local.apple ? "0:0" : "584792:584792"
  entrypoint    = local.apple ? ["/usr/sbin/named"] : null
  command       = local.apple ? ["-g", "-u", "584792"] : null
  security_opts = ["no-new-privileges:true"]

  # Apple has no sysctls, and a non-root process gets no effective capabilities there. So
  # named starts as root with just enough to bind port 53, then drops to the BIND user itself.
  capabilities = {
    drop = ["ALL"]
    add  = local.apple ? ["CAP_NET_BIND_SERVICE", "CAP_SETUID", "CAP_SETGID"] : null
  }

  ports = [for protocol in(local.bridge ? ["udp", "tcp"] : []) : {
    internal = 53
    external = var.publish_port
    protocol = protocol
    # Apple's -p takes an IPv6 host address in brackets only.
    ip = local.apple && strcontains(var.publish_address, ":") ? "[${var.publish_address}]" : var.publish_address
  }]

  volumes = [{ volume_name = module.zones_volume.name, container_path = "/var/cache/bind" }]

  uploads = concat(
    # Files with secrets are readable by the BIND user only, and rndc.key also by group root,
    # which the health check runs as on apple (without CAP_DAC_OVERRIDE). Mode and owner apply on the apple
    # backend only (Docker uploads are root-owned and world-readable, see container/run).
    [for f in ["named.conf", "named.conf.options", "named.conf.keys", "named.conf.dnssec", "named.conf.local", "rndc.key"] : {
      file    = "/etc/bind/${f}"
      content = local.config[f]
      mode    = f == "named.conf.keys" ? "0400" : f == "rndc.key" ? "0440" : null
      owner   = f == "named.conf.keys" ? "584792:584792" : f == "rndc.key" ? "584792:0" : null
    }],
    [for f in local.hsm_files : {
      file    = f == "p11nethsm.conf" ? "/etc/nitrokey/p11nethsm.conf" : "/etc/bind/${f}"
      content = local.hsm_config[f]
      mode    = f == "openssl.cnf" ? null : "0400"
      owner   = f == "openssl.cnf" ? null : "584792:584792"
    }],
  )

  healthcheck = {
    test         = ["CMD", "rndc", "status"]
    start_period = "10s"
    interval     = "30s"
    timeout      = "5s"
    retries      = 3
  }

  wait         = true
  wait_timeout = 120
}
