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
      condition     = !var.expose_nethsm || (local.deploy_nethsm && var.domain_name != null)
      error_message = "expose_nethsm needs deploy_nethsm and domain_name."
    }
    precondition {
      condition     = local.kms || local.deploy_nethsm
      error_message = "Nothing to deploy: set kms_enabled or deploy_nethsm."
    }
  }
}

module "kms_image" {
  count  = local.kms ? 1 : 0
  source = "../../container/image"

  backend  = var.container_backend
  name     = local.image_name
  platform = local.is_nethsm ? "linux/amd64" : null

  build = {
    context    = "${path.module}/files"
    target     = local.is_nethsm ? "nethsm" : "softhsm"
    platform   = local.is_nethsm ? "linux/amd64" : null
    build_args = { COSMIAN_IMAGE_TAG = var.cosmian_image_tag }
  }

  triggers = {
    # Only what the image uses: editing the tests or notes in files/ must not replace the KMS.
    files = sha256(join("", [for f in ["Dockerfile", "cosmian-entrypoint.sh", "cosmian-provision.sh", "create_kek.py", "kms.toml.tftpl", "p11nethsm.conf.tftpl"] : filesha256("${path.module}/files/${f}")]))
  }
}

module "network" {
  count  = local.needs_network && data.external.network.result.create == "true" ? 1 : 0
  source = "../../container/network"

  backend = var.container_backend
  name    = var.network_name
  labels  = { (var.network_label) = "managed" }
}

module "kms_volume" {
  for_each = local.volumes
  source   = "../../container/volume"

  backend = var.container_backend
  name    = "${local.volume_prefix}-${each.key}"
  owner   = "65532:65532" # the KMS user
}

# MARK: - Authentication server

resource "tls_private_key" "session" {
  count = local.kms ? 1 : 0

  algorithm   = "ECDSA"
  ecdsa_curve = "P256"
}

module "auth_setup_image" {
  count  = local.kms ? 1 : 0
  source = "../../container/image"

  backend      = var.container_backend
  name         = "busybox:1.38.0"
  keep_locally = true
}

module "auth_image" {
  count  = local.kms ? 1 : 0
  source = "../../container/image"

  backend = var.container_backend
  name    = "ghcr.io/cosmian/auth-verifier:${var.auth_image_tag}"
}

module "auth_volume" {
  count  = local.kms ? 1 : 0
  source = "../../container/volume"

  backend = var.container_backend
  name    = "cosmian-auth-data"
  owner   = "1000:1000" # the auth server user
}

module "auth_setup" {
  count  = local.kms ? 1 : 0
  source = "../../container/run"

  backend        = var.container_backend
  name           = "cosmian-auth-setup"
  image          = module.auth_setup_image[0].image_id
  image_revision = module.auth_setup_image[0].image_revision
  network_mode   = var.container_backend == "docker" ? "none" : null
  must_run       = false
  attach         = true
  command        = ["sh", "-ec", "chown -R 1000:1000 /data"]

  volumes = [{ volume_name = module.auth_volume[0].name, container_path = "/data" }]
}

module "auth" {
  count      = local.kms ? 1 : 0
  source     = "../../container/run"
  depends_on = [module.auth_setup]

  backend        = var.container_backend
  name           = "cosmian-auth"
  image          = module.auth_image[0].image_id
  image_revision = module.auth_image[0].image_revision
  restart        = "unless-stopped"
  user           = "1000:1000"
  security_opts  = ["no-new-privileges:true"]
  capabilities   = { drop = ["ALL"] }
  networks       = [{ name = local.network, aliases = ["cosmian-auth"] }]
  volumes        = [{ volume_name = module.auth_volume[0].name, container_path = "/data" }]
  labels         = local.auth_labels

  # Private keys: 0600 and owned by the server user. Only the Apple backend honours mode and owner;
  # the Docker provider's upload block has neither, so the files stay 0644 there.
  uploads = [for f in nonsensitive(keys(local.auth_files)) : {
    file    = "/etc/cosmian/${f}"
    content = local.auth_files[f]
    mode    = endswith(f, ".key") ? "0600" : null
    owner   = endswith(f, ".key") ? "1000:1000" : null
  }]

  log_driver = "json-file"
  log_opts   = { "max-size" = "500m", "max-file" = "2" }

  healthcheck = {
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

module "kms" {
  count      = local.kms ? 1 : 0
  source     = "../../container/run"
  depends_on = [module.auth, module.nethsm_provisioner, terraform_data.checks]

  backend        = var.container_backend
  name           = "cosmian"
  image          = module.kms_image[0].image_id
  image_revision = module.kms_image[0].image_revision
  platform       = local.is_nethsm ? "linux/amd64" : null
  restart        = "unless-stopped"
  user           = "65532:65532"
  env            = local.kms_env
  security_opts  = ["no-new-privileges:true"]
  capabilities   = { drop = ["ALL"] }
  networks       = [{ name = local.network }]
  labels         = local.traefik_labels

  volumes = [for k, path in local.volumes : {
    volume_name    = module.kms_volume[k].name
    container_path = path
  }]

  uploads = concat(
    # Private keys: 0600 and owned by the KMS user (Apple backend; Docker uploads are 0644).
    [for f in nonsensitive(keys(local.certs)) : {
      file    = "/certs/${f}"
      content = local.certs[f]
      mode    = endswith(f, ".key") ? "0600" : null
      owner   = endswith(f, ".key") ? "65532:65532" : null
    }],
    [{ file = "/opt/kms.toml", content = local.kms_config }],
    local.is_nethsm ? [{ file = "/etc/nitrokey/p11nethsm.conf", content = local.nethsm_pkcs11_conf }] : [],
  )

  healthcheck = {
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

module "nethsm_image" {
  count  = local.deploy_nethsm ? 1 : 0
  source = "../../container/image"

  backend  = var.container_backend
  name     = "nitrokey/nethsm:${var.nethsm_image_tag}"
  platform = "linux/amd64"
}

module "nethsm_provisioner_image" {
  count  = local.deploy_nethsm ? 1 : 0
  source = "../../container/image"

  backend = var.container_backend
  name    = "curlimages/curl:${var.nethsm_provisioner_image_tag}"
}

module "nethsm_volume" {
  count  = local.deploy_nethsm ? 1 : 0
  source = "../../container/volume"

  backend = var.container_backend
  name    = "cosmian-nethsm-data"
}

# Test image: its capability and user needs are unverified, so it is not hardened.
module "nethsm" {
  count      = local.deploy_nethsm ? 1 : 0
  source     = "../../container/run"
  depends_on = [terraform_data.checks]

  backend        = var.container_backend
  name           = "nethsm"
  image          = module.nethsm_image[0].image_id
  image_revision = module.nethsm_image[0].image_revision
  platform       = "linux/amd64"
  restart        = "unless-stopped"
  networks       = [{ name = local.network, aliases = ["nethsm"] }]
  ports          = [{ internal = 8443, external = var.nethsm_port, ip = "127.0.0.1" }]
  volumes        = [{ volume_name = module.nethsm_volume[0].name, container_path = "/data" }]
  labels         = local.nethsm_labels

  log_driver = "json-file"
  log_opts   = { "max-size" = "500m", "max-file" = "2" }
}

# Provisions the NetHSM, then stays up to unlock it after every restart.
module "nethsm_provisioner" {
  count      = local.deploy_nethsm ? 1 : 0
  source     = "../../container/run"
  depends_on = [module.nethsm]

  backend        = var.container_backend
  name           = "nethsm-provisioner"
  image          = module.nethsm_provisioner_image[0].image_id
  image_revision = module.nethsm_provisioner_image[0].image_revision
  restart        = "unless-stopped"
  security_opts  = ["no-new-privileges:true"]
  entrypoint     = ["/bin/sh"]
  command        = ["/provision.sh"]
  capabilities   = { drop = ["ALL"] }
  networks       = [{ name = local.network }]

  env = [
    "NETHSM_URL=https://nethsm:8443",
    "NETHSM_AUTO_UNLOCK=true",
    "NETHSM_UNLOCK_PASSPHRASE=${try(var.nethsm.unlock_passphrase, "")}",
    "NETHSM_ADMIN_PASSPHRASE=${try(var.nethsm.administrator_passphrase, "")}",
    "NETHSM_OPERATOR_PASSPHRASE=${try(var.nethsm.operator_passphrase, "")}",
  ]

  uploads = [{ file = "/provision.sh", content = file("${path.module}/files/cosmian-provision.sh") }]

  log_driver = "json-file"
  log_opts   = { "max-size" = "500m", "max-file" = "2" }

  healthcheck = {
    test         = ["CMD-SHELL", "test -f /tmp/provisioned && curl -kfsS https://nethsm:8443/api/v1/health/ready"]
    start_period = "60s"
    interval     = "5s"
    timeout      = "3s"
    retries      = 24
  }

  wait         = true
  wait_timeout = 180
}
