# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

locals {
  apple    = var.container_backend == "apple"
  cert_dir = "/etc/traefik/certs"

  tls_files = {
    certFile = "${local.cert_dir}/tls.crt"
    keyFile  = "${local.cert_dir}/tls.key"
  }

  dynamic_config = yamlencode({
    tls = {
      certificates = [local.tls_files]
      stores       = { default = { defaultCertificate = local.tls_files } }
      options      = { default = { minVersion = "VersionTLS12" } }
    }
    http = {
      serversTransports = {
        cosmian = {
          serverName = var.kms_server_name # default "cosmian"; must be a SAN of the KMS cert
          rootCAs    = ["${local.cert_dir}/kms-ca.crt"]
        }
        # The NetHSM test instance makes its own self-signed certificate when provisioned.
        nethsm = {
          insecureSkipVerify = true
        }
      }
    }
  })

  command = concat([
    "--log.level=INFO",
    "--accesslog=true",
    ],
    # Docker discovery needs the Docker socket; on apple the file provider carries the routes.
    local.apple ? [] : ["--providers.docker=true", "--providers.docker.exposedbydefault=false"],
    [
      "--providers.file.directory=/etc/traefik/dynamic",
      "--entrypoints.web.address=:80",
      # A port, not the entrypoint name: the name resolves to the internal :443, while clients
      # reach HTTPS on https_port.
      "--entrypoints.web.http.redirections.entrypoint.to=:${var.https_port}",
      "--entrypoints.web.http.redirections.entrypoint.scheme=https",
      "--entrypoints.websecure.address=:443",
      # Long-lived gRPC streams
      "--entrypoints.websecure.transport.respondingTimeouts.readTimeout=0",
      "--entrypoints.websecure.transport.respondingTimeouts.writeTimeout=0",
      "--entrypoints.websecure.transport.respondingTimeouts.idleTimeout=0",
      # TLS passthrough to Cosmian
      "--entrypoints.kms-mtls.address=:9998",
      "--entrypoints.kmip.address=:5696",
      "--entrypoints.kms-auth.address=:8443",
      "--serverstransport.forwardingtimeouts.responseheadertimeout=0s",
      "--serverstransport.forwardingtimeouts.idleconntimeout=0s",
      "--ping=true",
  ])

  # routes is ignored on docker, so it is not parsed there: a malformed label cannot fail the plan.
  routes = { for owner, route in var.routes : owner => route if local.apple }

  # Docker labels of the services behind Traefik, as the file provider reads them: the labels
  # this repository's modules set are routers (rule, entrypoints, tls, tls.passthrough, service,
  # priority) and services (loadbalancer.server.port and scheme, serverstransport).
  route_labels = flatten([
    for owner, route in local.routes : [
      for key, value in route.labels : {
        owner   = owner
        address = route.address
        value   = value
        id      = join("/", regex("^traefik\\.(http|tcp)\\.(routers|services)\\.([^.]+)\\.", key))
        rest    = regex("^traefik\\.(?:http|tcp)\\.(?:routers|services)\\.[^.]+\\.(.+)$", key)[0]
      } if can(regex("^traefik\\.(http|tcp)\\.(routers|services)\\.[^.]+\\.", key))
      # Like the Docker provider, a service with traefik.enable=false is not exposed.
    ] if lower(lookup(route.labels, "traefik.enable", "true")) != "false"
  ])

  # Keys that only the Docker provider understands; the file provider config below drops them.
  supported_label = "^traefik\\.(enable|docker\\.network|http\\.routers\\.[^.]+\\.(rule|entrypoints|service|tls|priority)|tcp\\.routers\\.[^.]+\\.(rule|entrypoints|service|tls|tls\\.passthrough|priority)|http\\.services\\.[^.]+\\.loadbalancer\\.(server\\.(port|scheme)|serverstransport)|tcp\\.services\\.[^.]+\\.loadbalancer\\.server\\.port)$"
  unsupported_labels = distinct(flatten([
    for owner, route in local.routes : [
      for key in keys(route.labels) : "${owner}: ${key}" if startswith(key, "traefik.") && !can(regex(local.supported_label, key))
    ] if lower(lookup(route.labels, "traefik.enable", "true")) != "false"
  ]))
  # The same router or service id from two services would silently use the first one.
  duplicate_ids = [
    for id in local.route_ids : id
    if length(distinct([for r in local.route_labels : r.owner if r.id == id])) > 1
  ]

  route_ids   = distinct([for r in local.route_labels : r.id])
  route_attrs = { for id in local.route_ids : id => merge([for r in local.route_labels : { (r.rest) = r.value } if r.id == id]...) }
  route_owner = { for id in local.route_ids : id => [for r in local.route_labels : r.address if r.id == id][0] }

  # Services that each address defines, for routers that name none.
  owner_services = { for proto in ["http", "tcp"] : proto => {
    for id in local.route_ids : local.route_owner[id] => split("/", id)[2]... if startswith(id, "${proto}/services/")
  } }

  routers = { for proto in ["http", "tcp"] : proto => {
    for id in local.route_ids : split("/", id)[2] => merge(
      {
        rule        = local.route_attrs[id].rule
        entryPoints = [for e in split(",", local.route_attrs[id].entrypoints) : trimspace(e)]
        # Like the Docker provider, a router without a service uses the only one its owner
        # defines, else the one named like the router.
        service = lookup(local.route_attrs[id], "service", try(one(local.owner_services[proto][local.route_owner[id]]), split("/", id)[2]))
      },
      proto == "http" && lower(lookup(local.route_attrs[id], "tls", "")) == "true" ? { tls = {} } : {},
      # A TCP router that has tls without passthrough terminates TLS; passthrough wins when both are set.
      proto == "tcp" && lower(lookup(local.route_attrs[id], "tls.passthrough", "")) == "true" ? { tls = { passthrough = true } } : {},
      proto == "tcp" && lower(lookup(local.route_attrs[id], "tls.passthrough", "")) != "true" && lower(lookup(local.route_attrs[id], "tls", "")) == "true" ? { tls = {} } : {},
      contains(keys(local.route_attrs[id]), "priority") ? { priority = tonumber(local.route_attrs[id].priority) } : {},
    ) if startswith(id, "${proto}/routers/")
  } }

  services = { for proto in ["http", "tcp"] : proto => {
    for id in local.route_ids : split("/", id)[2] => {
      loadBalancer = merge(
        {
          servers = [proto == "http" ? {
            url = "${lookup(local.route_attrs[id], "loadbalancer.server.scheme", "http")}://${local.route_owner[id]}:${local.route_attrs[id]["loadbalancer.server.port"]}"
            } : {
            address = "${local.route_owner[id]}:${local.route_attrs[id]["loadbalancer.server.port"]}"
          }]
        },
        proto == "http" && contains(keys(local.route_attrs[id]), "loadbalancer.serverstransport") ? { serversTransport = split("@", local.route_attrs[id]["loadbalancer.serverstransport"])[0] } : {},
      )
    } if startswith(id, "${proto}/services/")
  } }

  routes_config = yamlencode({ for proto in ["http", "tcp"] : proto => {
    routers  = local.routers[proto]
    services = local.services[proto]
  } if length(local.routers[proto]) + length(local.services[proto]) > 0 })
}
