# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

variable "dns_provider" {
  description = "DNS-01 backend: cloudflare or rfc2136."
  type        = string
  default     = "cloudflare"

  validation {
    condition     = contains(["cloudflare", "rfc2136"], var.dns_provider)
    error_message = "dns_provider must be cloudflare or rfc2136"
  }
}

variable "domain_name" {
  description = "Public zone. The certificate covers it and *.<domain_name>."
  type        = string
}

variable "email" {
  description = "ACME account contact."
  type        = string
}

variable "recursive_nameservers" {
  description = "Resolvers for the propagation check. Empty uses the system's."
  type        = list(string)
  default     = []
}

variable "output_dir" {
  description = "Where to write the certificate and key. Null writes nothing."
  type        = string
  default     = null
}

# MARK: - Cloudflare

variable "cloudflare_api_token" {
  description = "Token with Zone:Read and DNS:Edit on the zone."
  type        = string
  default     = null
  sensitive   = true
}

# MARK: - RFC2136

variable "dns_server" {
  description = "DNS server that accepts the RFC2136 update, as host:port."
  type        = string
  default     = null
}

variable "tsig_key_name" {
  type    = string
  default = "acme"
}

variable "tsig_secret" {
  type      = string
  default   = null
  sensitive = true
}
