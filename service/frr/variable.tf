# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

variable "image_tag" {
  type    = string
  default = "10.2.1"
}

variable "hostname" {
  type    = string
  default = "frr"
}

variable "router_id" {
  description = "Host IPv4 address on the bridge the peers live on."
  type        = string

  validation {
    condition     = can(cidrnetmask("${var.router_id}/32"))
    error_message = "router_id must be an IPv4 address"
  }
}

variable "local_asn" {
  description = "ASN of this FRR instance. The cluster module's bgp.peer_asn defaults to the same number."
  type        = number
  default     = 64512
}

variable "peer_asn" {
  description = "ASN of the peers, the cluster nodes. The cluster module's bgp.local_asn defaults to the same number."
  type        = number
  default     = 64513
}

variable "listen_ranges" {
  description = "IPv4 and IPv6 CIDRs that may open a BGP session."
  type        = list(string)

  validation {
    condition     = length(var.listen_ranges) > 0 && alltrue([for r in var.listen_ranges : can(cidrhost(r, 0))])
    error_message = "give at least one valid CIDR"
  }
}

variable "advertise_networks" {
  description = "IPv4 and IPv6 prefixes to advertise to peers."
  type        = list(string)
  default     = []
}

variable "bgp_password" {
  description = "MD5 password (TCP-MD5) for BGP sessions with peers. Null disables authentication."
  type        = string
  default     = null
  sensitive   = true
  nullable    = true

  validation {
    condition     = var.bgp_password == null ? true : length(var.bgp_password) > 0 && length(var.bgp_password) <= 80
    error_message = "bgp_password must be 1-80 characters, or null"
  }
}

variable "container_backend" {
  description = "Container backend: docker (the Docker API) or apple (Apple's container CLI, macOS). Apple has no host networking, so FRR peers from its own address there."
  type        = string
  default     = "docker"

  validation {
    condition     = contains(["docker", "apple"], var.container_backend)
    error_message = "container_backend must be docker or apple."
  }
}
