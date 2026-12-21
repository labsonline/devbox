# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

variable "dns_provider" {
  description = "DNS-01 backend: cloudflare or rfc2136."
  type        = string
  nullable    = false
  default     = "cloudflare"

  validation {
    condition     = contains(["cloudflare", "rfc2136"], var.dns_provider)
    error_message = "dns_provider must be cloudflare or rfc2136"
  }
}

variable "domain_name" {
  description = "Public zone, lower case with no wildcard and no trailing dot. The certificate covers it and *.<domain_name>."
  type        = string

  validation {
    condition     = can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", var.domain_name)) && try(length(var.domain_name) <= 251, false)
    error_message = "domain_name must be a lower-case domain name such as example.com, without a wildcard or a trailing dot."
  }
}

variable "email" {
  description = "ACME account contact."
  type        = string

  validation {
    condition     = can(regex("^[^@\\s]+@[^@\\s]+\\.[^@\\s]+$", var.email))
    error_message = "email must be an email address."
  }
}

variable "recursive_nameservers" {
  description = "Resolvers for the propagation check, as host:port. Empty uses the system's, which times out with a vague error when they cannot see the public records (split-horizon DNS): set public resolvers then."
  type        = list(string)
  nullable    = false
  default     = []

  validation {
    condition = alltrue([
      for n in var.recursive_nameservers :
      (can(regex("^[^:\\s]+:[0-9]{1,5}$", n)) || can(regex("^\\[[0-9a-fA-F:]+\\]:[0-9]{1,5}$", n))) &&
      try(tonumber(regex("[0-9]+$", n)) >= 1 && tonumber(regex("[0-9]+$", n)) <= 65535, false)
    ])
    error_message = "recursive_nameservers entries must be host:port with a port from 1 to 65535."
  }
}

variable "pre_check_delay" {
  description = "Seconds to wait after each DNS challenge record before the CA is asked to validate, for slow propagation. The delay applies per name (the certificate has two), so halve what you need."
  type        = number
  nullable    = false
  default     = 0

  validation {
    condition     = var.pre_check_delay >= 0 && floor(var.pre_check_delay) == var.pre_check_delay
    error_message = "pre_check_delay must be a whole number of seconds."
  }
}

variable "min_days_remaining" {
  description = "Renew when fewer days than this remain before expiry. Renewal happens only when apply runs inside that window: nothing renews in the background, so schedule applies more often than this."
  type        = number
  nullable    = false
  default     = 30

  validation {
    condition     = var.min_days_remaining >= 1 && floor(var.min_days_remaining) == var.min_days_remaining
    error_message = "min_days_remaining must be a whole number of days, at least 1."
  }
}

variable "output_dir" {
  description = "Where to write the certificate and key (mode 0600 for the key, directories 0700). Null writes nothing."
  type        = string
  default     = null

  validation {
    condition     = var.output_dir == null ? true : length(trimspace(var.output_dir)) > 0
    error_message = "output_dir must not be empty: use null to write nothing."
  }
}

# MARK: - Cloudflare

variable "cloudflare_api_token" {
  description = "Cloudflare API token with Zone:Read and DNS:Edit on the zone. Required for dns_provider cloudflare."
  type        = string
  default     = null
  sensitive   = true
}

# MARK: - RFC2136

variable "dns_server" {
  description = "DNS server that accepts the RFC2136 update, as host:port. Required for dns_provider rfc2136."
  type        = string
  default     = null

  validation {
    condition = var.dns_server == null ? true : (
      can(regex("^([^:\\s]+|\\[[0-9a-fA-F:]+\\]):[0-9]{1,5}$", var.dns_server)) &&
      try(tonumber(regex("[0-9]+$", var.dns_server)) >= 1 && tonumber(regex("[0-9]+$", var.dns_server)) <= 65535, false)
    )
    error_message = "dns_server must be host:port with a port from 1 to 65535."
  }
}

variable "tsig_key_name" {
  description = "Name of the TSIG key BIND grants the update to. It must match a key of the bind module's tsig_grants; the default is the bind module's TXT-only certmanager key, which is enough for ACME."
  type        = string
  nullable    = false
  default     = "certmanager"

  # lego sends an unsigned update when the key name is empty.
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{0,62}$", var.tsig_key_name))
    error_message = "tsig_key_name must be lower-case letters, digits and hyphens, starting with a letter."
  }
}

variable "tsig_secret" {
  description = "Base64 secret of that TSIG key. Required for dns_provider rfc2136."
  type        = string
  default     = null
  sensitive   = true
}

variable "tsig_algorithm" {
  description = "TSIG algorithm of the key, as BIND names it. tsig-keygen makes hmac-sha256 keys unless asked otherwise."
  type        = string
  nullable    = false
  default     = "hmac-sha256"

  validation {
    condition     = contains(["hmac-sha256", "hmac-sha384", "hmac-sha512"], var.tsig_algorithm)
    error_message = "tsig_algorithm must be hmac-sha256, hmac-sha384 or hmac-sha512."
  }
}
