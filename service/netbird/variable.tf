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
  description = "base64 of 32 bytes. Changing it orphans the existing store. Optional with nethsm: null generates one inside the init step, and a given one is imported on the first start only."
  type        = string
  default     = null
  sensitive   = true

  validation {
    condition     = var.encryption_key == null ? true : can(regex("^[A-Za-z0-9+/]{43}=$", var.encryption_key))
    error_message = "encryption_key must come from `openssl rand -base64 32`"
  }
}

variable "nethsm" {
  description = <<-EOT
    Opt-in: keep the store encryption key wrapped by an AES key on a NetHSM, so that its
    plaintext is never in the Terraform state, the uploaded configuration or a disk. null
    keeps today's behaviour and encryption_key is then required.
      - address: host:port the containers can reach, such as host.docker.internal:8443.
      - ca_cert: PEM of the CA that signed the NetHSM's certificate; null uses the system
        trust. insecure skips the checks (needed for the self-signed test instance).
      - administrator_*: used once, by the init step, to create the AES key. The server
        gets the operator only. Passphrases must not contain quotes or backslashes.
      - key_id: the AES key; created when missing.
  EOT
  type = object({
    address                  = string
    ca_cert                  = optional(string)
    insecure                 = optional(bool, false)
    operator_username        = optional(string, "operator")
    operator_passphrase      = string
    administrator_username   = optional(string, "admin")
    administrator_passphrase = string
    key_id                   = optional(string, "netbird-store")
  })
  default   = null
  sensitive = true

  validation {
    condition = var.nethsm == null ? true : alltrue([
      for p in [var.nethsm.operator_passphrase, var.nethsm.administrator_passphrase] : !can(regex("[\"\\\\]", p))
    ])
    error_message = "nethsm passphrases must not contain quotes or backslashes."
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

variable "container_backend" {
  description = "Container backend: docker (the Docker API) or apple (Apple's container CLI, macOS). Apple has no extra host entries, so nethsm.address must resolve from inside the container there."
  type        = string
  default     = "docker"

  validation {
    condition     = contains(["docker", "apple"], var.container_backend)
    error_message = "container_backend must be docker or apple."
  }
}
