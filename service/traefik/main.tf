# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

module "image" {
  source = "../../container/image"

  backend = var.container_backend
  name    = "traefik:${var.image_tag}"
}

# Fails the plan on Apple routes the generated file provider config would silently drop.
resource "terraform_data" "checks" {
  lifecycle {
    precondition {
      condition     = !local.apple || length(local.unsupported_labels) == 0
      error_message = "routes use Traefik labels the apple backend does not carry over: ${join(", ", local.unsupported_labels)}. Supported: router rule, entrypoints, service, tls and priority, plus tls.passthrough on TCP routers; service loadbalancer.server.port, plus .scheme and .serverstransport on HTTP services."
    }
    precondition {
      condition     = local.apple || var.docker_gid != null
      error_message = "docker_gid is required on the docker backend, so that Traefik can read the Docker socket."
    }
    precondition {
      condition     = local.apple || (var.netbird_network == null) == (var.netbird_address == null)
      error_message = "on the docker backend set netbird_network and netbird_address together: NetBird trusts only that address as its proxy."
    }
    # Checked here, not in the variable: a validation may reference another variable only from Terraform 1.9.
    precondition {
      condition     = length([for port in [var.http_port, var.https_port] : port if contains([9998, 5696], port) || port == var.kms_auth_port]) == 0
      error_message = "http_port and https_port must not be 9998, 5696 or kms_auth_port: Traefik publishes the KMS and authentication entrypoints there."
    }
    precondition {
      condition     = var.kms_auth_port == null ? true : !contains([9998, 5696], var.kms_auth_port)
      error_message = "kms_auth_port must not be 9998 or 5696: Traefik publishes the KMS entrypoints there."
    }
    precondition {
      condition     = !local.host || !local.apple
      error_message = "network_mode = \"host\" is not available on the apple backend."
    }
    precondition {
      condition     = !local.host || var.netbird_network == null
      error_message = "netbird_network needs network_mode = \"bridge\": a container on the host network joins no other network."
    }
    precondition {
      condition     = length(local.listen_v4) <= 1 && length(local.listen_v6) <= 1
      error_message = "listen_addresses takes at most one IPv4 and one IPv6 address."
    }
    precondition {
      condition     = var.https_port != var.http_port
      error_message = "https_port must differ from http_port."
    }
    precondition {
      condition     = !local.apple || length(local.duplicate_ids) == 0
      error_message = "routes define the same router or service id from more than one service: ${join(", ", local.duplicate_ids)}."
    }
  }
}

check "routes_only_on_apple" {
  assert {
    condition     = local.apple || length(var.routes) == 0
    error_message = "routes is only read on the apple backend; Docker discovers services from labels, so these are ignored."
  }
}

check "apple_has_routes" {
  assert {
    condition     = !local.apple || length(var.routes) > 0
    error_message = "routes is empty, so Traefik routes nothing on the apple backend: pass the traefik_routes outputs."
  }
}

check "netbird_address_not_on_apple" {
  assert {
    condition     = !local.apple || var.netbird_address == null
    error_message = "netbird_address is ignored on the apple backend: Apple's container cannot set a fixed address, so NetBird's trusted proxy will not match."
  }
}

module "traefik" {
  source     = "../../container/run"
  depends_on = [terraform_data.checks]

  backend        = var.container_backend
  name           = "traefik"
  image          = module.image.image_id
  image_revision = module.image.image_revision
  restart        = "unless-stopped"
  command        = local.command
  network_mode   = local.host ? "host" : null

  # Apple's container has no sysctl to let a non-root user bind ports 80 and 443, no Docker
  # socket and no supplementary groups: Traefik runs as root there with only the capability to
  # bind, and routes come from the generated file-provider config instead of Docker labels.
  user          = local.apple ? "0:0" : "65532:65532"
  group_add     = local.apple ? null : [var.docker_gid]
  security_opts = local.apple ? null : ["no-new-privileges:true", "label=disable"]
  # Docker refuses network sysctls on the host network: the host must let non-root bind 80 and 443.
  sysctls = local.apple || local.host ? null : { "net.ipv4.ip_unprivileged_port_start" = "0" }

  capabilities = {
    drop = ["ALL"]
    add  = local.apple ? ["CAP_NET_BIND_SERVICE"] : null
  }

  networks = local.host ? [] : concat(
    [{ name = var.kms_network, aliases = ["kms.${var.domain_name}"] }],
    var.netbird_network == null ? [] : [{
      name         = var.netbird_network
      ipv4_address = var.netbird_address
      aliases      = ["vpn.${var.domain_name}"]
    }],
  )

  ports = local.host ? [] : concat([
    { internal = 80, external = var.http_port },
    { internal = 443, external = var.https_port },
    # Cosmian: REST with client certificate, and KMIP.
    { ip = var.bind_address, internal = 9998, external = 9998 },
    { ip = var.bind_address, internal = 5696, external = 5696 },
    ],
    # Cosmian authentication server admin API: this host only.
    var.kms_auth_port == null ? [] : [{ ip = "127.0.0.1", internal = 8443, external = var.kms_auth_port }],
  )

  volumes = local.apple ? [] : [{
    host_path      = "/var/run/docker.sock"
    container_path = "/var/run/docker.sock"
    read_only      = true
  }]

  uploads = concat(
    [
      { file = "/etc/traefik/dynamic/tls.yml", content = local.dynamic_config },
      { file = local.tls_files.certFile, content = var.certificate.cert },
      { file = local.tls_files.keyFile, content = var.certificate.key },
      { file = "${local.cert_dir}/kms-ca.crt", content = var.kms_ca },
    ],
    local.apple ? [{ file = "/etc/traefik/dynamic/routes.yml", content = local.routes_config }] : [],
  )

  log_driver = "json-file"
  log_opts   = { "max-size" = "500m", "max-file" = "2" }

  healthcheck = {
    test         = concat(["CMD", "traefik", "healthcheck", "--ping"], local.host ? ["--entrypoints.traefik.address=${local.ping_address}"] : [])
    start_period = "10s"
    interval     = "10s"
    timeout      = "5s"
    retries      = 3
  }

  wait         = true
  wait_timeout = 120
}
