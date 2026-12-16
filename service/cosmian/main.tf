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
    label = local.network_label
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

resource "docker_container" "kms" {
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
