# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

variable "docker_gid" {
  description = "Numeric id of the group that owns the Docker socket on the host (stat -c %g /var/run/docker.sock). The container joins it to read the socket, and a read-only mount still allows the full Docker API, so Traefik can start any container. The module always mounts the socket and has no option for a socket proxy. Required on the docker backend, unused on the apple backend."
  type        = string
  default     = null

  validation {
    condition     = var.docker_gid == null ? true : can(regex("^[0-9]+$", var.docker_gid))
    error_message = "docker_gid must be a numeric group id."
  }
}

variable "image_tag" {
  description = "Tag of the traefik image, pinned to the index digest (tag@sha256:...). The default is v3.6.25."
  type        = string
  nullable    = false
  default     = "v3.6@sha256:31267173a15b4944e797a76ffd9c419707c8d8b32fe5b610f80cd0cfa05f372d"
}

variable "domain_name" {
  description = "Base domain: Traefik serves vpn.<domain_name> (NetBird), kms.<domain_name> (Cosmian) and nethsm.<domain_name> (the NetHSM test instance, when exposed)."
  type        = string
  nullable    = false

  validation {
    condition     = can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", var.domain_name))
    error_message = "domain_name must be a lower-case domain name such as example.com."
  }
}

variable "certificate" {
  description = "Covers vpn. and kms.<domain_name>, and nethsm.<domain_name> when the NetHSM is exposed; pki/acme's certificate output."
  type        = object({ cert = string, key = string })
  nullable    = false
  sensitive   = true
}

variable "kms_network" {
  description = "Name of the network Cosmian is on (its network_name output)."
  type        = string
  nullable    = false
}

variable "kms_ca" {
  description = "PEM of the CA that signed Cosmian's server certificate."
  type        = string
  nullable    = false
}

variable "kms_server_name" {
  description = "A SAN of Cosmian's server certificate."
  type        = string
  nullable    = false
  default     = "cosmian"
}

variable "netbird_network" {
  description = "Name of the network NetBird is on (its network_name output). Null leaves NetBird out."
  type        = string
  default     = null
}

variable "netbird_address" {
  description = "Fixed address NetBird trusts as its reverse proxy. Docker only: Apple's container cannot set an address, and a value there only draws a warning."
  type        = string
  default     = null
}

variable "container_backend" {
  description = "Container backend: docker (the Docker API) or apple (Apple's container CLI, macOS). Apple has no Docker socket: routes then come from the routes variable, and netbird_address is not applied."
  type        = string
  nullable    = false
  default     = "docker"

  validation {
    condition     = contains(["docker", "apple"], var.container_backend)
    error_message = "container_backend must be docker or apple."
  }
}

variable "routes" {
  description = "Services behind Traefik, for the apple backend (docker discovers them from labels). address is the container name on the shared network; labels are the Traefik labels the service sets, as in the traefik_routes outputs of the cosmian and netbird modules."
  type = map(object({
    address = string
    labels  = map(string)
  }))
  nullable = false
  default  = {}
}

variable "http_port" {
  description = "Host port for HTTP. Below 1024 needs root on macOS."
  type        = number
  nullable    = false
  default     = 80

  validation {
    condition     = var.http_port >= 1 && var.http_port <= 65535 && floor(var.http_port) == var.http_port
    error_message = "http_port must be a port number."
  }
}

variable "https_port" {
  description = "Host port for HTTPS. Below 1024 needs root on macOS. HTTP requests are redirected to this port. NetBird and Cosmian build their public URLs without a port, so logins and public URLs work only on 443."
  type        = number
  nullable    = false
  default     = 443

  validation {
    condition     = var.https_port >= 1 && var.https_port <= 65535 && floor(var.https_port) == var.https_port
    error_message = "https_port must be a port number."
  }
}

variable "kms_auth_port" {
  description = "Host port, on loopback, for the Cosmian authentication server admin API. Null publishes no port, for a host where Cosmian does not run or where something else holds 8443."
  type        = number
  default     = 8443

  validation {
    condition     = var.kms_auth_port == null ? true : var.kms_auth_port >= 1 && var.kms_auth_port <= 65535 && floor(var.kms_auth_port) == var.kms_auth_port
    error_message = "kms_auth_port must be a port number or null."
  }
}

variable "bind_address" {
  description = "Host address that publishes the Cosmian KMS ports (9998 and 5696). Loopback by default, so only this machine reaches the KMS; set 0.0.0.0 to open it to the network. The HTTP and HTTPS ports always publish on every interface, and kms_auth_port on loopback only."
  type        = string
  nullable    = false
  default     = "127.0.0.1"

  validation {
    condition     = can(cidrhost("${var.bind_address}/32", 0)) || can(cidrhost("${var.bind_address}/128", 0))
    error_message = "bind_address must be an IPv4 or IPv6 address."
  }
}

variable "network_mode" {
  description = "bridge publishes the ports from the networks Traefik joins. host shares the Docker host's network: kms_network is not joined, and the host must let non-root bind http_port and https_port (net.ipv4.ip_unprivileged_port_start). Docker only."
  type        = string
  nullable    = false
  default     = "bridge"

  validation {
    condition     = contains(["bridge", "host"], var.network_mode)
    error_message = "network_mode must be bridge or host."
  }
}

variable "listen_addresses" {
  description = "Host mode only: the addresses HTTP and HTTPS listen on, at most one IPv4 and one IPv6. Empty listens on every address. With both, IPv6 has its own entrypoints, web6 and websecure6, which a router must name to be reachable over IPv6."
  type        = list(string)
  nullable    = false
  default     = []

  validation {
    condition     = alltrue([for a in var.listen_addresses : can(cidrhost("${a}/${strcontains(a, ":") ? 128 : 32}", 0))])
    error_message = "listen_addresses must be IPv4 or IPv6 addresses."
  }
}
