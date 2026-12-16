# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

variable "name" {
  description = "Organization name, also used in the CA common names."
  type        = string
}

variable "leaves" {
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
      !contains(["ca", "ca-bundle", "intermediate", "intermediate-full", "root"], name) && !endswith(name, "-key")
    ])
    error_message = "leaf names must not be ca, ca-bundle, intermediate, intermediate-full or root, or end in -key"
  }

  validation {
    condition     = alltrue([for name in keys(var.leaves) : can(regex("^[A-Za-z0-9_-]+$", name))])
    error_message = "leaf names may contain only letters, digits, _ and -"
  }
}

variable "output_dir" {
  description = "Where PEM files are written. Keep it out of git."
  type        = string
}

variable "mldsa_enabled" {
  type    = bool
  default = false
}
