# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

resource "terraform_data" "checks" {
  lifecycle {
    precondition {
      condition     = local.hsm || nonsensitive(var.encryption_key != null)
      error_message = "encryption_key is required unless nethsm is set."
    }
    precondition {
      condition     = !local.hsm || nonsensitive(var.encryption_key != null) || var.generate_store_key
      error_message = "without encryption_key, nethsm generates a new store key unless the data volume already holds a wrapped one, and a new key orphans existing data. Set generate_store_key = true to allow it, or supply the current encryption_key to import it."
    }
  }
}

module "setup_image" {
  source = "../../container/image"

  backend      = var.container_backend
  name         = "busybox:1.38.0"
  keep_locally = true
}

module "server_image" {
  source = "../../container/image"

  backend = var.container_backend
  name    = "netbirdio/netbird-server:${var.server_image_tag}"
}

# The pulled image above stays as is; this one adds curl, yq and the wrapper that unwraps the
# store key, and replaces it only when nethsm is set.
module "server_hsm_image" {
  count  = local.hsm ? 1 : 0
  source = "../../container/image"

  backend = var.container_backend
  name    = "netbird-server-nethsm:${var.server_image_tag}"

  build = {
    context    = "${path.module}/files/hsm"
    build_args = { SERVER_IMAGE_TAG = var.server_image_tag }
  }

  triggers = {
    files = sha256(join("", [for f in fileset("${path.module}/files/hsm", "*") : filesha256("${path.module}/files/hsm/${f}")]))
  }
}

module "dashboard_image" {
  source = "../../container/image"

  backend = var.container_backend
  name    = "netbirdio/dashboard:${var.dashboard_image_tag}"
}

module "network" {
  count  = data.external.network.result.create == "true" ? 1 : 0
  source = "../../container/network"

  backend = var.container_backend
  name    = var.network_name
  labels  = { (var.network_label) = "managed" }

  ipam_config = [{
    subnet  = var.subnet
    gateway = cidrhost(var.subnet, 1)
  }]
}

module "data_volume" {
  source = "../../container/volume"

  backend = var.container_backend
  name    = "netbird-data"
  owner   = "65532:65532" # the server user
}

module "setup" {
  source = "../../container/run"

  backend        = var.container_backend
  name           = "netbird-setup"
  image          = module.setup_image.image_id
  image_revision = module.setup_image.image_revision
  network_mode   = var.container_backend == "docker" ? "none" : null
  must_run       = false
  attach         = true
  command        = ["sh", "-ec", "chown -R 65532:65532 /data && chmod 755 /data"]

  volumes = [{ volume_name = module.data_volume.name, container_path = "/data" }]
}

# Wraps the store key on the NetHSM, once, with the administrator. The server then gets the
# operator only.
module "hsm_init" {
  count      = local.hsm ? 1 : 0
  source     = "../../container/run"
  depends_on = [module.setup]

  backend        = var.container_backend
  name           = "netbird-hsm-init"
  image          = module.server_hsm_image[0].image_id
  image_revision = module.server_hsm_image[0].image_revision
  user           = "65532:65532"
  entrypoint     = ["/usr/local/bin/netbird-start"]
  command        = ["init"]
  networks       = [{ name = local.network }]
  must_run       = false
  attach         = true

  # Holds the administrator passphrase: no capabilities, no new privileges, nothing writable
  # but the data volume and a small tmpfs for curl's credential file.
  capabilities  = { drop = ["ALL"] }
  security_opts = ["no-new-privileges:true"]
  read_only     = true
  tmpfs         = { "/tmp" = "rw,noexec,nosuid,size=1m,uid=65532,mode=0700" }

  env = concat(local.hsm_env, [
    "NETHSM_ADMIN_USERNAME=${local.hsm_admin}",
    "NETHSM_ADMIN_PASSPHRASE=${try(var.nethsm.administrator_passphrase, "")}",
    "NETBIRD_STORE_KEY=${var.encryption_key == null ? "" : var.encryption_key}",
  ])

  hosts   = [for h in local.hsm_hosts : { host = split(":", h)[0], ip = split(":", h)[1] }]
  volumes = [{ volume_name = module.data_volume.name, container_path = "/var/lib/netbird" }]
  uploads = local.hsm_ca == null ? [] : [{ file = "/etc/netbird/nethsm-ca.pem", content = local.hsm_ca }]
}

module "server" {
  source     = "../../container/run"
  depends_on = [module.setup, module.hsm_init, terraform_data.checks]

  backend        = var.container_backend
  name           = "netbird"
  image          = local.hsm ? module.server_hsm_image[0].image_id : module.server_image.image_id
  image_revision = local.hsm ? module.server_hsm_image[0].image_revision : module.server_image.image_revision
  restart        = "unless-stopped"
  user           = var.container_backend == "apple" ? "0:0" : "65532:65532"
  security_opts  = ["no-new-privileges:true"]
  entrypoint     = local.hsm ? ["/usr/local/bin/netbird-start"] : null
  command        = local.hsm ? ["run"] : ["--config", "/etc/netbird/config.yaml"]
  env            = local.hsm ? local.hsm_env : null
  # The decrypted key and the rendered configuration live here and nowhere else.
  tmpfs = local.hsm ? { "/run/netbird" = "rw,noexec,nosuid,size=1m,uid=65532,mode=0700" } : null

  hosts = [for h in local.hsm_hosts : { host = split(":", h)[0], ip = split(":", h)[1] }]
  # Apple has no sysctl to let a non-root user bind port 80, so the server runs as root there
  # with only the capabilities to bind it and to write the volume it does not own.
  capabilities = {
    drop = ["ALL"]
    add  = var.container_backend == "apple" ? ["CAP_NET_BIND_SERVICE", "CAP_DAC_OVERRIDE"] : null
  }
  # On Docker the non-root user binds port 80 through this sysctl, set in the container's own
  # network namespace (recent Docker already defaults it to 0).
  sysctls  = var.container_backend == "docker" ? { "net.ipv4.ip_unprivileged_port_start" = "80" } : null
  networks = [{ name = local.network }]
  ports    = [{ internal = var.stun_port, external = var.stun_port, protocol = "udp" }]
  volumes  = [{ volume_name = module.data_volume.name, container_path = "/var/lib/netbird" }]
  labels   = local.server_labels

  uploads = concat(
    [{ file = local.hsm ? "/etc/netbird/config.yaml.tmpl" : "/etc/netbird/config.yaml", content = local.config }],
    local.hsm_ca == null ? [] : [{ file = "/etc/netbird/nethsm-ca.pem", content = local.hsm_ca }],
  )

  log_driver = "json-file"
  log_opts   = { "max-size" = "500m", "max-file" = "2" }

  healthcheck = {
    test         = ["CMD", "bash", "-c", "exec 4<>/dev/tcp/127.0.0.1/80 && exec 3<>/dev/tcp/127.0.0.1/9090 && printf 'GET /metrics HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n' >&3 && head -1 <&3 | grep -q 200"]
    start_period = "10s"
    interval     = "10s"
    timeout      = "5s"
    retries      = 3
  }

  wait         = true
  wait_timeout = 120
}

module "dashboard" {
  source = "../../container/run"

  backend        = var.container_backend
  name           = "dashboard"
  image          = module.dashboard_image.image_id
  image_revision = module.dashboard_image.image_revision
  restart        = "unless-stopped"
  security_opts  = ["no-new-privileges:true"]
  env            = [for k, v in local.dashboard_env : "${k}=${v}"]

  # No `user`: supervisord in this image requires root
  capabilities = {
    drop = ["ALL"]
    add = [
      "CAP_CHOWN", "CAP_DAC_OVERRIDE",
      "CAP_SETGID", "CAP_SETUID",
      "CAP_NET_BIND_SERVICE",
    ]
  }

  networks = [{ name = local.network }]
  labels   = local.dashboard_labels

  log_driver = "json-file"
  log_opts   = { "max-size" = "500m", "max-file" = "2" }

  healthcheck = {
    test         = ["CMD", "curl", "-fs", "http://127.0.0.1:80/"]
    start_period = "10s"
    interval     = "10s"
    timeout      = "5s"
    retries      = 3
  }

  wait         = true
  wait_timeout = 120
}
