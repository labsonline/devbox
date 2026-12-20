# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

variable "docker_gid" {
  description = "docker group id on the target host: stat -c %g /var/run/docker.sock"
  type        = string
}

variable "image_tag" {
  type    = string
  default = "v3.6"
}

variable "domain_name" {
  type = string
}

variable "certificate" {
  description = "Covers vpn. and kms.<domain_name>; pki/acme's certificate output."
  type        = object({ cert = string, key = string })
  sensitive   = true
}

variable "kms_network" {
  type = string
}

variable "kms_ca" {
  description = "PEM of the CA that signed Cosmian's server certificate."
  type        = string
}

variable "kms_server_name" {
  description = "A SAN of Cosmian's server certificate."
  type        = string
  default     = "cosmian"
}

variable "netbird_network" {
  type    = string
  default = null
}

variable "netbird_address" {
  description = "Fixed address NetBird trusts as its reverse proxy."
  type        = string
  default     = null
}

variable "container_backend" {
  description = "Container backend: docker (the Docker API) or apple (Apple's container CLI, macOS). Apple has no Docker socket: routes then come from the routes variable, and netbird_address is not applied."
  type        = string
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
  default = {}
}

variable "http_port" {
  description = "Host port for HTTP. Below 1024 needs root on macOS. Redirects still point at the websecure entrypoint's own port."
  type        = number
  default     = 80
}

variable "https_port" {
  description = "Host port for HTTPS. Below 1024 needs root on macOS."
  type        = number
  default     = 443
}
