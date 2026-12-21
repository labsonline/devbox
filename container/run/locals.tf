# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

locals {
  docker = var.backend == "docker"

  # Settings Apple's container cannot honour: dropped, and listed in the unsupported output.
  unsupported = compact([
    var.restart == null ? "" : "restart",
    var.security_opts == null ? "" : "security_opts",
    var.sysctls == null ? "" : "sysctls",
    var.log_driver == null ? "" : "log_driver",
    var.log_opts == null ? "" : "log_opts",
    var.group_add == null ? "" : "group_add",
    var.privileged == null ? "" : "privileged",
    length(var.hosts) == 0 ? "" : "hosts",
    anytrue([for n in var.networks : n.ipv4_address != null]) ? "ipv4_address" : "",
  ])

  env_map = { for e in coalesce(var.env, []) : split("=", e)[0] => substr(e, length(split("=", e)[0]) + 1, -1) }

  spec = {
    name  = var.name
    image = var.image
    # Part of the spec, so a rebuilt image changes the hash the driver compares.
    image_revision = var.image_revision
    platform       = var.platform
    command        = coalesce(var.command, [])
    entrypoint     = coalesce(var.entrypoint, [])
    env            = local.env_map
    user           = var.user
    cap_add        = try(coalesce(var.capabilities.add, []), [])
    cap_drop       = try(coalesce(var.capabilities.drop, []), [])
    read_only      = coalesce(var.read_only, false)
    tmpfs          = [for path, options in coalesce(var.tmpfs, {}) : options == "" ? path : "${path}:${options}"]
    volumes = [for v in var.volumes : {
      source    = coalesce(v.volume_name, v.host_path)
      target    = v.container_path
      read_only = coalesce(v.read_only, false)
    }]
    ports = [for p in var.ports : {
      internal = p.internal
      external = coalesce(p.external, p.internal)
      ip       = p.ip
      protocol = coalesce(p.protocol, "tcp")
    }]
    networks = [for n in var.networks : { name = n.name, aliases = coalesce(n.aliases, []) }]
    labels   = var.labels
    uploads = [for u in var.uploads : {
      target      = u.file
      content_b64 = base64encode(u.content)
      mode        = u.mode != null ? u.mode : (coalesce(u.executable, false) ? "0755" : "0644")
      uid         = u.owner == null ? null : tonumber(split(":", u.owner)[0])
      gid         = u.owner == null ? null : tonumber(split(":", u.owner)[1])
    }]
    healthcheck  = var.healthcheck
    must_run     = coalesce(var.must_run, true)
    wait         = coalesce(var.wait, true)
    wait_timeout = "${coalesce(var.wait_timeout, 300)}s"
  }
}
