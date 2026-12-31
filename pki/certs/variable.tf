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

variable "csrs" {
  description = "External CA certificate signing requests to sign with the root CA, by name. The name is the file name stem of <name>.pem and <name>-chain.pem. Each result is a CA certificate. max_path_length is unset (no limit) by default; the tls provider cannot write a limit of 0."
  type = map(object({
    csr_pem               = string
    validity_period_hours = optional(number, 17520)
    early_renewal_hours   = optional(number, 8760)
    max_path_length       = optional(number)
  }))
  default = {}

  validation {
    condition     = alltrue([for name in keys(var.csrs) : can(regex("^[A-Za-z0-9_-]+$", name))])
    error_message = "csrs names may contain only letters, digits, _ and -"
  }

  validation {
    condition = alltrue([
      for name in keys(var.csrs) :
      !contains(["ca", "ca-bundle", "intermediate", "intermediate-full", "root"], lower(name)) &&
      !endswith(lower(name), "-key") && !endswith(lower(name), "-chain")
    ])
    error_message = "csrs names must not be ca, ca-bundle, intermediate, intermediate-full or root, or end in -key or -chain (in any case)"
  }

  validation {
    condition     = length(distinct([for name in keys(var.csrs) : lower(name)])) == length(var.csrs)
    error_message = "csrs names must differ by more than case"
  }

  validation {
    condition     = alltrue([for c in var.csrs : can(regex("^\\s*-----BEGIN (NEW )?CERTIFICATE REQUEST-----", c.csr_pem))])
    error_message = "csr_pem must be a PEM certificate request"
  }

  validation {
    condition = alltrue([
      for c in var.csrs :
      c.validity_period_hours >= 1 && c.validity_period_hours <= 43800 &&
      c.early_renewal_hours >= 0 && c.early_renewal_hours < c.validity_period_hours
    ])
    error_message = "validity_period_hours must be 1 to 43800 (the life of the root), and early_renewal_hours 0 or more and below it"
  }

  validation {
    # 0 is rejected rather than accepted and lost: the tls provider drops it (hashicorp/terraform-provider-tls#827).
    condition     = alltrue([for c in var.csrs : c.max_path_length == null ? true : c.max_path_length >= 1 && floor(c.max_path_length) == c.max_path_length])
    error_message = "max_path_length must be null or a whole number, 1 or more: the tls provider cannot write 0"
  }
}

variable "external_root" {
  description = "Set to make this an intermediate CA under a root held elsewhere: no root is created, and intermediate.csr is written for that root to sign. Pass back each signed chain (the intermediate, then the root). Leaves are issued on a chain only once it is signed."
  type = object({
    chain_pem       = optional(string)
    mldsa_chain_pem = optional(string)
  })
  default = null

  validation {
    condition = alltrue([
      for chain in [try(var.external_root.chain_pem, null), try(var.external_root.mldsa_chain_pem, null)] :
      chain == null ? true : length(regexall("-----BEGIN CERTIFICATE-----", chain)) == 2
    ])
    error_message = "each chain must hold two certificates: the signed intermediate, then the root"
  }
}

variable "issuer_dir" {
  description = "Set to issue leaves under an intermediate CA that another instance owns: its output_dir. No CA is created. Not with external_root, csrs or mldsa_csrs."
  type        = string
  default     = null
}

variable "root_cert_pem" {
  description = "Set, with root_key_pem, to make an intermediate CA and sign it here with a root that another instance owns. No root is created. The root key ends up in this instance's state."
  type        = string
  default     = null
}

variable "root_key_pem" {
  description = "Private key of root_cert_pem."
  type        = string
  default     = null
  sensitive   = true
}

variable "root_mldsa_dir" {
  description = "With root_cert_pem and mldsa_enabled: the mldsa directory of the root's output_dir."
  type        = string
  default     = null
}

variable "mldsa_csrs" {
  description = "External ML-DSA CA signing requests to sign with the ML-DSA root, by file name stem. Needs mldsa_enabled."
  type        = map(string)
  default     = {}

  validation {
    condition     = alltrue([for csr in var.mldsa_csrs : can(regex("^\\s*-----BEGIN (NEW )?CERTIFICATE REQUEST-----", csr))])
    error_message = "mldsa_csrs values must be PEM certificate requests"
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
