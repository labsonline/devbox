# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

variable "name" {
  description = "Organization name, also used in the CA common names."
  type        = string
}

variable "leaves" {
  description = "Leaf certificates by name. The name is the file name stem, so it is checked without regard to case. usage is server or client; a server leaf needs a DNS name or an IP address."
  type = map(object({
    common_name  = string
    usage        = string # "server" or "client"
    dns_names    = optional(list(string), [])
    ip_addresses = optional(list(string), [])
  }))

  validation {
    condition     = alltrue([for l in var.leaves : contains(["server", "client"], l.usage)])
    error_message = "usage must be server or client"
  }

  validation {
    condition = alltrue([
      for name in keys(var.leaves) :
      !contains(["ca", "ca-bundle", "intermediate", "intermediate-full", "root"], lower(name)) && !endswith(lower(name), "-key")
    ])
    error_message = "leaf names must not be ca, ca-bundle, intermediate, intermediate-full or root, or end in -key (in any case: macOS and Windows file systems ignore case)"
  }

  validation {
    condition     = length(distinct([for name in keys(var.leaves) : lower(name)])) == length(var.leaves)
    error_message = "leaf names must differ by more than case"
  }

  validation {
    condition = alltrue([
      for l in var.leaves :
      l.usage != "server" || length(l.dns_names) + length(l.ip_addresses) > 0
    ])
    error_message = "a server leaf needs at least one DNS name or IP address"
  }

  validation {
    condition     = alltrue([for l in var.leaves : length(l.common_name) > 0 && alltrue([for d in l.dns_names : can(regex("^[A-Za-z0-9*._-]+$", d))])])
    error_message = "common_name must not be empty, and DNS names may contain only letters, digits, * . _ and -"
  }

  validation {
    condition     = alltrue([for l in var.leaves : alltrue([for ip in l.ip_addresses : can(cidrhost("${ip}/${strcontains(ip, ":") ? 128 : 32}", 0))])])
    error_message = "ip_addresses must be IPv4 or IPv6 addresses"
  }

  validation {
    condition     = alltrue([for l in var.leaves : alltrue([for ip in l.ip_addresses : !strcontains(ip, "%")])])
    error_message = "IPv6 zone IDs (fe80::1%eth0) are not valid in a certificate"
  }

  validation {
    condition     = alltrue([for name in keys(var.leaves) : can(regex("^[A-Za-z0-9_-]+$", name))])
    error_message = "leaf names may contain only letters, digits, _ and -"
  }
}

variable "output_dir" {
  description = "Where PEM files are written. Keep it out of git."
  type        = string

  validation {
    condition     = length(trimspace(var.output_dir)) > 0
    error_message = "output_dir must not be empty."
  }
}

variable "mldsa_enabled" {
  description = "Also issue a post-quantum (ML-DSA) chain into <output_dir>/mldsa with the same leaves. Needs OpenSSL 3.5 or later and uv with Python 3.14."
  type        = bool
  default     = false
}
