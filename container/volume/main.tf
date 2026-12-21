# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

resource "docker_volume" "this" {
  count = var.backend == "docker" ? 1 : 0
  name  = var.name

  lifecycle {
    prevent_destroy = true # volumes hold keys, tokens and databases
  }
}

# A new Docker volume is root-owned; hand it to the owner once, as the apple driver does on every apply.
# Needs the docker CLI on the host that runs Terraform, pointed at the same daemon as the provider.
resource "terraform_data" "docker_owner" {
  count      = var.backend == "docker" && var.owner != null ? 1 : 0
  depends_on = [docker_volume.this]

  triggers_replace = [docker_volume.this[0].name, var.owner, var.chown_image]

  provisioner "local-exec" {
    command     = "docker run --rm --user 0:0 --volume \"$VOLUME:/data\" \"$IMAGE\" chown \"$OWNER\" /data"
    environment = { VOLUME = var.name, IMAGE = var.chown_image, OWNER = var.owner }
  }
}

resource "terraform_data" "apple" {
  count = var.backend == "apple" ? 1 : 0

  # Only the name replaces the volume: the owner and chown image are applied when it is created,
  # and changing them must never plan a replacement that prevent_destroy would block.
  triggers_replace = [var.name]
  input            = local.spec

  provisioner "local-exec" {
    command     = "${path.module}/../../scripts/container-driver.py up volume"
    environment = { SPEC = jsonencode(local.spec) }
  }

  provisioner "local-exec" {
    when        = destroy
    command     = "${path.module}/../../scripts/container-driver.py down volume"
    environment = { SPEC = jsonencode(self.input) }
  }

  lifecycle {
    prevent_destroy = true # volumes hold keys, tokens and databases
  }
}
