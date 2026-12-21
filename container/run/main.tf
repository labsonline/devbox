# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

resource "terraform_data" "checks" {
  count = local.docker ? 0 : 1

  lifecycle {
    precondition {
      condition     = local.docker || var.network_mode == null
      error_message = "${var.name}: network_mode is not available on the apple backend; join a network instead."
    }
    precondition {
      condition     = local.docker || !anytrue([for v in var.volumes : try(strcontains(v.host_path, "docker.sock"), false)])
      error_message = "${var.name}: the Docker socket does not exist on the apple backend."
    }
  }
}

resource "docker_container" "this" {
  count      = local.docker ? 1 : 0
  depends_on = [terraform_data.checks]

  name          = var.name
  image         = var.image
  platform      = var.platform
  command       = var.command
  entrypoint    = var.entrypoint
  env           = var.env
  user          = var.user
  read_only     = var.read_only
  tmpfs         = var.tmpfs
  restart       = var.restart
  security_opts = var.security_opts
  sysctls       = var.sysctls
  log_driver    = var.log_driver
  log_opts      = var.log_opts
  group_add     = var.group_add
  privileged    = var.privileged
  network_mode  = var.network_mode
  must_run      = var.must_run
  attach        = var.attach
  wait          = var.wait
  wait_timeout  = var.wait_timeout

  dynamic "capabilities" {
    for_each = var.capabilities == null ? [] : [var.capabilities]
    content {
      add  = capabilities.value.add
      drop = capabilities.value.drop
    }
  }

  dynamic "networks_advanced" {
    for_each = var.networks
    content {
      name         = networks_advanced.value.name
      aliases      = networks_advanced.value.aliases
      ipv4_address = networks_advanced.value.ipv4_address
    }
  }

  dynamic "volumes" {
    for_each = var.volumes
    content {
      volume_name    = volumes.value.volume_name
      host_path      = volumes.value.host_path
      container_path = volumes.value.container_path
      read_only      = volumes.value.read_only
    }
  }

  dynamic "host" {
    for_each = var.hosts
    content {
      host = host.value.host
      ip   = host.value.ip
    }
  }

  dynamic "ports" {
    for_each = var.ports
    content {
      internal = ports.value.internal
      external = ports.value.external
      ip       = ports.value.ip
      protocol = ports.value.protocol
    }
  }

  dynamic "labels" {
    for_each = var.labels
    content {
      label = labels.key
      value = labels.value
    }
  }

  dynamic "upload" {
    for_each = var.uploads
    content {
      file       = upload.value.file
      content    = upload.value.content
      executable = upload.value.executable
    }
  }

  dynamic "healthcheck" {
    for_each = var.healthcheck == null ? [] : [var.healthcheck]
    content {
      test         = healthcheck.value.test
      interval     = healthcheck.value.interval
      timeout      = healthcheck.value.timeout
      retries      = healthcheck.value.retries
      start_period = healthcheck.value.start_period
    }
  }

  lifecycle {
    postcondition {
      # exit_code is absent when the container failed to start; that start error is the
      # one worth reporting, so the check must not fail on the missing attribute.
      condition     = var.must_run != false || try(self.exit_code, 0) == 0
      error_message = "${var.name} exited with a non-zero code."
    }
  }
}

resource "terraform_data" "apple" {
  count      = local.docker ? 0 : 1
  depends_on = [terraform_data.checks]

  triggers_replace = [sha256(jsonencode(local.spec))]
  input            = local.spec

  provisioner "local-exec" {
    command     = "${path.module}/../../scripts/container-driver.py up container"
    environment = { SPEC = jsonencode(local.spec) }
  }

  provisioner "local-exec" {
    when        = destroy
    command     = "${path.module}/../../scripts/container-driver.py down container"
    environment = { SPEC = jsonencode(self.input) }
  }
}
