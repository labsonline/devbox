# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

variable "zone" { type = string }
variable "ns_ipv4" { type = string }

variable "ns_ipv6" {
  type    = string
  default = ""
}

variable "image_tag" {
  type    = string
  default = "9.20-26.04_edge"
}

variable "tsig_grants" {
  type = map(list(string))
  default = {
    "terraform" = ["ANY"]
    externaldns = ["ANY"]
    certmanager = ["TXT"]
  }
}

variable "tsig_secrets" {
  type      = map(string)
  sensitive = true
}

variable "rndc_secret" {
  type      = string
  sensitive = true
}

variable "default_ttl" {
  type    = number
  default = 300
}

variable "static_ns" {
  description = "Subdomain of the zone => addresses of the DNS servers that answer for it."
  type        = map(list(string))
  default     = {}

  validation {
    condition     = alltrue([for servers in values(var.static_ns) : length(servers) > 0])
    error_message = "each static_ns entry needs at least one server address"
  }
}

variable "network_mode" {
  description = "host, or bridge (Docker Desktop)."
  type        = string
  default     = "host"

  validation {
    condition     = contains(["host", "bridge"], var.network_mode)
    error_message = "network_mode must be host or bridge"
  }
}

variable "publish_address" {
  description = "Host address that publishes port 53 in bridge mode."
  type        = string
  default     = "127.0.0.1"
}
