# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

variable "cosmian_image_tag" {
  type    = string
  default = "5.30.0"
}

variable "auth_image_tag" {
  type    = string
  default = "0.5.0"
}

variable "tls" {
  description = "PEM content. CA must verify both the server and client certificates."
  type = object({
    ca          = string
    server_cert = string
    server_key  = string
    client_cert = string # CN=admin, the HSM admin
    client_key  = string
    auth_cert   = string # authentication server, SAN cosmian-auth and localhost
    auth_key    = string
  })
  sensitive = true
}

variable "token_pin" {
  type      = string
  sensitive = true
}

variable "p12_password" {
  type      = string
  sensitive = true
}

variable "domain_name" {
  description = "Set to route kms.<domain> through Traefik."
  type        = string
  default     = null
}

variable "network_name" {
  description = "Docker network, required with domain_name."
  type        = string
  default     = "cosmian"
}

variable "network_label" {
  type = string
}
