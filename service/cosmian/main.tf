# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

# Rules that span variables, checked once for the whole module.
resource "terraform_data" "checks" {
  lifecycle {
    precondition {
      condition     = !local.kms || (var.tls != null && var.p12_password != null)
      error_message = "tls and p12_password are required when kms_enabled is true."
    }
    precondition {
      condition     = !local.kms || local.is_nethsm || var.token_pin != null
      error_message = "token_pin is required for the softhsm2 backend."
    }
    precondition {
      condition     = !(local.is_nethsm || local.deploy_nethsm) || var.nethsm != null
      error_message = "nethsm is required for the nethsm backend and for deploy_nethsm."
    }
    precondition {
      condition     = !local.is_nethsm || local.deploy_nethsm || local.nethsm_address != null
      error_message = "nethsm.address is required when hsm_backend is nethsm and no test instance is deployed."
    }
    precondition {
      condition     = !local.deploy_nethsm || local.nethsm_insecure || length(local.nethsm_pins) > 0
      error_message = "The test instance's certificate is self-signed: set nethsm.insecure or nethsm.sha256_fingerprints."
    }
    precondition {
      condition     = !local.deploy_nethsm || (local.nethsm_username == "operator" && try(var.nethsm.administrator_passphrase, null) != null && try(var.nethsm.unlock_passphrase, null) != null)
      error_message = "deploy_nethsm needs nethsm.administrator_passphrase and nethsm.unlock_passphrase, and the operator user is named operator."
    }
    precondition {
      condition     = local.kms || local.deploy_nethsm
      error_message = "Nothing to deploy: set kms_enabled or deploy_nethsm."
    }
  }
}

resource "docker_image" "kms" {
  count = local.kms ? 1 : 0

  name     = local.image_name
  platform = local.is_nethsm ? "linux/amd64" : null

  build {
    context    = "${path.module}/files"
    target     = local.is_nethsm ? "nethsm" : "softhsm"
    platform   = local.is_nethsm ? "linux/amd64" : null
    build_args = { COSMIAN_IMAGE_TAG = var.cosmian_image_tag }
  }

  triggers = {
    files = sha256(join("", [for f in fileset("${path.module}/files", "*") : filesha256("${path.module}/files/${f}")]))
  }
}

resource "docker_network" "this" {
  count = local.needs_network && data.external.network.result.create == "true" ? 1 : 0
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
  name     = "${local.volume_prefix}-${each.key}"

  lifecycle {
    prevent_destroy = true # stored keys and the HSM token
  }
}

# MARK: - Authentication server

resource "tls_private_key" "session" {
  count = local.kms ? 1 : 0

  algorithm   = "ECDSA"
  ecdsa_curve = "P256"
}

resource "docker_image" "auth_setup" {
  count = local.kms ? 1 : 0

  name         = "busybox:1.38.0"
  keep_locally = true
}

resource "docker_image" "auth" {
  count = local.kms ? 1 : 0

  name = "ghcr.io/cosmian/auth-verifier:${var.auth_image_tag}"
}

resource "docker_volume" "auth" {
  count = local.kms ? 1 : 0

  name = "cosmian-auth-data"

  lifecycle {
    prevent_destroy = true # realms and users
  }
}

resource "docker_container" "auth_setup" {
  count = local.kms ? 1 : 0

  name         = "cosmian-auth-setup"
  image        = docker_image.auth_setup[0].image_id
  network_mode = "none"
  must_run     = false
  attach       = true
  command      = ["sh", "-ec", "chown -R 1000:1000 /data"]

  volumes {
    volume_name    = docker_volume.auth[0].name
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
  count      = local.kms ? 1 : 0
  depends_on = [docker_container.auth_setup]

  name          = "cosmian-auth"
  image         = docker_image.auth[0].image_id
  restart       = "unless-stopped"
  user          = "1000:1000"
  security_opts = ["no-new-privileges:true"]

  capabilities { drop = ["ALL"] }

  networks_advanced {
    name    = local.network
    aliases = ["cosmian-auth"]
  }

  volumes {
    volume_name    = docker_volume.auth[0].name
    container_path = "/data"
  }

  dynamic "labels" {
    for_each = local.auth_labels
    content {
      label = labels.key
      value = labels.value
    }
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
  count      = local.kms ? 1 : 0
  depends_on = [docker_container.auth, docker_container.nethsm_provisioner, terraform_data.checks]

  name     = "cosmian"
  image    = docker_image.kms[0].image_id
  platform = local.is_nethsm ? "linux/amd64" : null
  restart  = "unless-stopped"
  user     = "65532:65532"

  env = local.kms_env

  security_opts = ["no-new-privileges:true"]

  capabilities { drop = ["ALL"] }

  networks_advanced {
    name = local.network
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

  dynamic "upload" {
    for_each = local.is_nethsm ? [1] : []
    content {
      file    = "/etc/nitrokey/p11nethsm.conf"
      content = local.nethsm_pkcs11_conf
    }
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

# MARK: - NetHSM test instance

resource "docker_image" "nethsm" {
  count = local.deploy_nethsm ? 1 : 0

  name     = "nitrokey/nethsm:${var.nethsm_image_tag}"
  platform = "linux/amd64"
}

resource "docker_image" "nethsm_provisioner" {
  count = local.deploy_nethsm ? 1 : 0

  name = "curlimages/curl:${var.nethsm_provisioner_image_tag}"
}

resource "docker_volume" "nethsm" {
  count = local.deploy_nethsm ? 1 : 0

  name = "cosmian-nethsm-data"

  lifecycle {
    prevent_destroy = true # the NetHSM's keys and users
  }
}

# Test image: its capability and user needs are unverified, so it is not hardened.
resource "docker_container" "nethsm" {
  count      = local.deploy_nethsm ? 1 : 0
  depends_on = [terraform_data.checks]

  name     = "nethsm"
  image    = docker_image.nethsm[0].image_id
  platform = "linux/amd64"
  restart  = "unless-stopped"

  networks_advanced {
    name    = local.network
    aliases = ["nethsm"]
  }

  ports {
    internal = 8443
    external = var.nethsm_port
    ip       = "127.0.0.1"
  }

  volumes {
    volume_name    = docker_volume.nethsm[0].name
    container_path = "/data"
  }

  log_driver = "json-file"
  log_opts   = { "max-size" = "500m", "max-file" = "2" }
}

# Provisions the NetHSM, then stays up to unlock it after every restart.
resource "docker_container" "nethsm_provisioner" {
  count      = local.deploy_nethsm ? 1 : 0
  depends_on = [docker_container.nethsm]

  name          = "nethsm-provisioner"
  image         = docker_image.nethsm_provisioner[0].image_id
  restart       = "unless-stopped"
  security_opts = ["no-new-privileges:true"]
  command       = ["/bin/sh", "/provision.sh"]

  capabilities { drop = ["ALL"] }

  env = [
    "NETHSM_URL=https://nethsm:8443",
    "NETHSM_AUTO_UNLOCK=true",
    "NETHSM_UNLOCK_PASSPHRASE=${try(var.nethsm.unlock_passphrase, "")}",
    "NETHSM_ADMIN_PASSPHRASE=${try(var.nethsm.administrator_passphrase, "")}",
    "NETHSM_OPERATOR_PASSPHRASE=${try(var.nethsm.operator_passphrase, "")}",
  ]

  networks_advanced { name = local.network }

  upload {
    file    = "/provision.sh"
    content = file("${path.module}/files/cosmian-provision.sh")
  }

  log_driver = "json-file"
  log_opts   = { "max-size" = "500m", "max-file" = "2" }

  healthcheck {
    test         = ["CMD-SHELL", "test -f /tmp/provisioned && curl -kfsS https://nethsm:8443/api/v1/health/ready"]
    start_period = "60s"
    interval     = "5s"
    timeout      = "3s"
    retries      = 24
  }

  wait         = true
  wait_timeout = 180
}
