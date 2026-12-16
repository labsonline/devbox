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
