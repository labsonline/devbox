# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

module "image" {
  source = "../../container/image"

  backend = var.container_backend
  name    = "quay.io/frrouting/frr:${var.image_tag}"
}

# Docker shares the host's network stack so FRR can peer on the host. Apple's container has
# no host networking: FRR joins the default network and peers from its own address.
module "frr" {
  source = "../../container/run"

  backend        = var.container_backend
  name           = "frr"
  image          = module.image.image_id
  image_revision = module.image.image_revision
  network_mode   = var.container_backend == "docker" ? "host" : null
  restart        = "unless-stopped"

  # No `user`: FRR starts as root and drops to frr (100:101) itself
  group_add     = ["101", "102"]
  security_opts = ["no-new-privileges:true"]

  capabilities = {
    drop = ["ALL"]
    add = concat(
      [
        "CAP_NET_ADMIN", "CAP_NET_RAW", "CAP_NET_BIND_SERVICE",
        # FRR 10.2's daemons ask for NET_ADMIN, NET_RAW and SYS_ADMIN when they start
        # (the privs_init "Wanted caps" check), so SYS_ADMIN stays.
        "CAP_SYS_ADMIN", "CAP_SETUID", "CAP_SETGID", "CAP_KILL",
      ],
      # Apple's container has no supplementary groups (group_add), which is how FRR reaches
      # its frr and frrvty owned files on docker; this stands in for them.
      var.container_backend == "apple" ? ["CAP_DAC_OVERRIDE"] : [],
    )
  }

  uploads = [
    { file = "/etc/frr/frr.conf", content = local.config },
    { file = "/etc/frr/daemons", content = local.daemons },
  ]

  log_driver = "json-file"
  log_opts   = { "max-size" = "500m", "max-file" = "2" }

  healthcheck = {
    test         = ["CMD", "vtysh", "-c", "show bgp summary json"]
    start_period = "10s"
    interval     = "30s"
    timeout      = "5s"
    retries      = 3
  }

  wait         = true
  wait_timeout = 120

  tmpfs = { for dir in ["/var/run/frr", "/var/lib/frr", "/var/tmp/frr"] : dir => "uid=100,gid=101,mode=2775" }
}
