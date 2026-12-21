# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

variable "image_tag" {
  description = "FRR image tag (quay.io/frrouting/frr)."
  type        = string
  default     = "10.2.1"
}

variable "hostname" {
  description = "Hostname that FRR reports."
  type        = string
  default     = "frr"

  validation {
    condition     = can(regex("^[A-Za-z0-9]([A-Za-z0-9.-]{0,62})$", var.hostname))
    error_message = "hostname must be letters, digits, dots and hyphens."
  }
}

variable "router_id" {
  description = "Host IPv4 address on the bridge the peers live on."
  type        = string

  validation {
    condition     = can(cidrnetmask("${var.router_id}/32"))
    error_message = "router_id must be an IPv4 address."
  }
}

variable "local_asn" {
  description = "ASN of this FRR instance. The cluster module's bgp.peer_asn defaults to the same number."
  type        = number
  default     = 64512

  validation {
    condition     = var.local_asn >= 1 && var.local_asn <= 4294967294 && floor(var.local_asn) == var.local_asn
    error_message = "local_asn must be an integer from 1 to 4294967294."
  }
}

variable "peer_asn" {
  description = "ASN of the peers, the cluster nodes. The cluster module's bgp.local_asn defaults to the same number."
  type        = number
  default     = 64513

  validation {
    condition     = var.peer_asn >= 1 && var.peer_asn <= 4294967294 && floor(var.peer_asn) == var.peer_asn
    error_message = "peer_asn must be an integer from 1 to 4294967294."
  }
}

variable "listen_ranges" {
  description = "IPv4 and IPv6 CIDRs that may open a BGP session."
  type        = list(string)
  nullable    = false

  validation {
    condition     = length(var.listen_ranges) > 0 && alltrue([for r in var.listen_ranges : can(cidrhost(r, 0))])
    error_message = "listen_ranges must be a non-empty list of CIDR prefixes."
  }

  validation {
    condition     = alltrue([for r in var.listen_ranges : try(tonumber(split("/", r)[1]) > 0, true)])
    error_message = "listen_ranges must not contain a /0 prefix, which lets any address open a session."
  }

  # bgpd rejects a range that overlaps another one and carries on without it. Exact repeats are
  # fine (locals.tf drops them). Invalid entries are left to the first validation.
  validation {
    condition = try(alltrue(flatten([
      for a in var.listen_ranges : [
        for b in var.listen_ranges :
        # Whether a contains b without being the same prefix.
        tonumber(split("/", a)[1]) < tonumber(split("/", b)[1])
        ? cidrhost("${split("/", b)[0]}/${split("/", a)[1]}", 0) != cidrhost(a, 0)
        : true
      ]
    ])), true)
    error_message = "listen_ranges must not overlap each other."
  }
}

variable "advertise_networks" {
  description = "IPv4 and IPv6 prefixes to advertise to peers."
  type        = list(string)
  default     = []
  nullable    = false

  validation {
    condition     = alltrue([for n in var.advertise_networks : can(cidrhost(n, 0))])
    error_message = "advertise_networks must be CIDR prefixes."
  }
}

variable "accept_networks" {
  description = "IPv4 and IPv6 prefixes that peers may announce to FRR, each also matching its more specific prefixes. Rendered as an inbound prefix list on the peer group, so nothing else is installed in the host's routing table. Empty accepts every prefix a peer announces: set it, and keep listen_ranges narrow."
  type        = list(string)
  default     = []
  nullable    = false

  validation {
    condition     = alltrue([for n in var.accept_networks : can(cidrhost(n, 0))])
    error_message = "accept_networks must be CIDR prefixes."
  }

  validation {
    condition     = length(var.accept_networks) <= 1500
    error_message = "accept_networks takes at most 1500 prefixes, so that every entry sorts before the final deny."
  }
}

variable "bgp_password" {
  description = "MD5 password (TCP-MD5) for BGP sessions with peers. Null disables authentication."
  type        = string
  default     = null
  sensitive   = true
  nullable    = true

  validation {
    condition     = var.bgp_password == null ? true : can(regex("^[!-~]{1,80}$", nonsensitive(var.bgp_password)))
    error_message = "bgp_password must be 1-80 printable characters without spaces, or null."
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
