# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

variable "domain_name" {
  description = "NetBird is server at vpn.<domain_name>."
  type        = string
}

variable "auth_secret" {
  type      = string
  sensitive = true
}

variable "encryption_key" {
  description = "base64 of 32 bytes. Changing it orphans the existing store."
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[A-Za-z0-9+/]{43}=$", var.encryption_key))
    error_message = "encryption_key must come from `openssl rand -base64 32`"
  }
}

variable "server_image_tag" {
  type    = string
  default = "0.85.1"
}

variable "dashboard_image_tag" {
  type    = string
  default = "v2.102.1"
}

variable "network_name" {
  type    = string
  default = "netbird"
}

variable "network_label" {
  type = string
}

variable "subnet" {
  description = "Subnet of the network. Traefik takes host number 10."
  type        = string
}

variable "stun_port" {
  type    = number
  default = 3478
}
