# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

resource "docker_image" "kms" {
  name = "cosmian-kms-softhsm:${var.cosmian_image_tag}"

  build {
    context    = "${path.module}/files"
    target     = "softhsm"
    build_args = { COSMIAN_IMAGE_TAG = var.cosmian_image_tag }
  }

  triggers = {
    files = sha256(join("", [for f in fileset("${path.module}/files", "*") : filesha256("${path.module}/files/${f}")]))
  }
}

resource "docker_network" "this" {
  count = data.external.network.result.create == "true" ? 1 : 0
  name  = var.network_name

  labels {
    label = var.network_label
    value = "managed"
  }

  lifecycle {
    ignore_changes = [ipv6] # the Docker daemon picks the default
  }
}

resource "docker_volume" "kms" {
  for_each = local.volumes
  name     = "cosmian-${each.key}"

  lifecycle {
    prevent_destroy = true # stored keys and the HSM token
  }
}

# MARK: - Authentication server

resource "tls_private_key" "session" {
  algorithm   = "ECDSA"
  ecdsa_curve = "P256"
}

resource "docker_image" "auth_setup" {
  name         = "busybox:1.38.0"
  keep_locally = true
}

resource "docker_image" "auth" {
  name = "ghcr.io/cosmian/auth-verifier:${var.auth_image_tag}"
}

resource "docker_volume" "auth" {
  name = "cosmian-auth-data"

  lifecycle {
    prevent_destroy = true # realms and users
  }
}

resource "docker_container" "auth_setup" {
  name         = "cosmian-auth-setup"
  image        = docker_image.auth_setup.image_id
  network_mode = "none"
  must_run     = false
  attach       = true
  command      = ["sh", "-ec", "chown -R 1000:1000 /data"]

  volumes {
    volume_name    = docker_volume.auth.name
    container_path = "/data"
  }

  lifecycle {
    postcondition {
      condition     = self.exit_code == 0
      error_message = "volume ownership setup failed"
    }
  }
}

resource "docker_container" "auth" {
  depends_on = [docker_container.auth_setup]

  name          = "cosmian-auth"
  image         = docker_image.auth.image_id
  restart       = "unless-stopped"
  user          = "1000:1000"
  security_opts = ["no-new-privileges:true"]

  capabilities { drop = ["ALL"] }

  networks_advanced {
    name    = local.network
    aliases = ["cosmian-auth"]
  }

  # Admin API: this host only.
  ports {
    ip       = "127.0.0.1"
    internal = 8443
    external = 8443
  }

  volumes {
    volume_name    = docker_volume.auth.name
    container_path = "/data"
  }

  dynamic "upload" {
    for_each = toset(nonsensitive(keys(local.auth_files)))
    content {
      file    = "/etc/cosmian/${upload.value}"
      content = local.auth_files[upload.value]
    }
  }

  log_driver = "json-file"
  log_opts   = { "max-size" = "500m", "max-file" = "2" }

  healthcheck {
    test         = ["CMD", "bash", "-c", "exec 3<>/dev/tcp/127.0.0.1/8443"]
    start_period = "10s"
    interval     = "5s"
    timeout      = "3s"
    retries      = 6
  }

  wait         = true
  wait_timeout = 90
}

# MARK: - KMS

resource "docker_container" "kms" {
  depends_on = [docker_container.auth]

  name    = "cosmian"
  image   = docker_image.kms.image_id
  restart = "unless-stopped"
  user    = "65532:65532"

  env = [
    "TOKEN_PIN=${var.token_pin}",
    "PKI_P12_PASSWORD=${var.p12_password}",
  ]

  security_opts = ["no-new-privileges:true"]

  capabilities { drop = ["ALL"] }

  networks_advanced {
    name = local.network
  }

  ports {
    internal = 9998
    external = 9998
  }

  ports {
    internal = 5696
    external = 5696
  }

  dynamic "volumes" {
    for_each = local.volumes
    content {
      volume_name    = docker_volume.kms[volumes.key].name
      container_path = volumes.value
    }
  }

  dynamic "labels" {
    for_each = local.traefik_labels
    content {
      label = labels.key
      value = labels.value
    }
  }

  dynamic "upload" {
    for_each = toset(nonsensitive(keys(local.certs)))
    content {
      file    = "/certs/${upload.value}"
      content = local.certs[upload.value]
    }
  }

  upload {
    file    = "/opt/kms.toml"
    content = local.kms_config
  }

  healthcheck {
    test         = ["CMD-SHELL", "openssl s_client -connect 127.0.0.1:5696 -cert /pki/client.pem -key /pki/client.key -CAfile /pki/ca.pem -verify_return_error </dev/null >/dev/null 2>&1"]
    start_period = "60s"
    interval     = "5s"
    timeout      = "3s"
    retries      = 24
  }

  wait         = true
  wait_timeout = 180
}
