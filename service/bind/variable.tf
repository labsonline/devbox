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

variable "publish_port" {
  description = "Host port that publishes DNS in bridge mode. Below 1024 needs root on macOS."
  type        = number
  default     = 53
}

variable "publish_address" {
  description = "Host address that publishes port 53 in bridge mode."
  type        = string
  default     = "127.0.0.1"
}

variable "dnssec_hsm" {
  description = <<-EOT
    Opt-in DNSSEC signing with keys held on a NetHSM. null leaves the zone unsigned.
    Builds an amd64 image of BIND with the OpenSSL pkcs11 provider and the NetHSM PKCS#11
    library. BIND creates its keys on the NetHSM, which needs the Administrator.
      - nethsm.address: host:port the container can reach, such as host.docker.internal:8443.
      - nethsm.sha256_fingerprints, nethsm.insecure: certificate pins, or skip the checks
        (needed for the self-signed test instance).
      - algorithm: a BIND key algorithm name; lifetimes are durations or "unlimited".
    The DS record to publish at the parent is not output; read it from the zone with
    dnssec-dsfromkey.
  EOT
  type = object({
    nethsm = object({
      address                  = string
      sha256_fingerprints      = optional(list(string), [])
      insecure                 = optional(bool, false)
      operator_username        = optional(string, "operator")
      operator_passphrase      = string
      administrator_username   = optional(string, "admin")
      administrator_passphrase = string
    })
    algorithm    = optional(string, "ecdsap256sha256")
    ksk_lifetime = optional(string, "unlimited")
    zsk_lifetime = optional(string, "unlimited")
  })
  default   = null
  sensitive = true
}

variable "hsm_ubuntu_tag" {
  description = "Ubuntu release the pkcs11 provider is taken from; it must match the one image_tag is built on."
  type        = string
  default     = "26.04"
}

variable "container_backend" {
  description = "Container backend: docker (the Docker API) or apple (Apple's container CLI, macOS). Apple has no host networking, so network_mode is ignored there and port 53 is published."
  type        = string
  default     = "docker"

  validation {
    condition     = contains(["docker", "apple"], var.container_backend)
    error_message = "container_backend must be docker or apple."
  }
}
