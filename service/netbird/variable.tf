# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

variable "domain_name" {
  description = "NetBird is served at vpn.<domain_name>."
  type        = string
  nullable    = false

  validation {
    condition     = can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", var.domain_name))
    error_message = "domain_name must be a lower-case domain name such as example.com."
  }
}

variable "auth_secret" {
  description = "Shared secret for the relay authentication. At least 16 printable characters without quotes or backslashes."
  type        = string
  nullable    = false
  sensitive   = true

  validation {
    condition     = nonsensitive(can(regex("^[!#-&(-\\[\\]-~]{16,}$", var.auth_secret)))
    error_message = "auth_secret must be at least 16 printable characters without spaces, quotes or backslashes."
  }
}

variable "encryption_key" {
  description = "base64 of 32 bytes. Changing it orphans the existing store. Optional with nethsm: null generates one inside the init step (only with generate_store_key), and a given one is imported on the first start only. A given key is stored in plaintext in the Terraform state and in the init container's environment."
  type        = string
  default     = null
  sensitive   = true

  validation {
    condition     = var.encryption_key == null ? true : nonsensitive(can(regex("^[A-Za-z0-9+/]{43}=$", var.encryption_key)))
    error_message = "encryption_key must come from `openssl rand -base64 32`"
  }
}

variable "generate_store_key" {
  description = "Allow nethsm without encryption_key, so the init step generates a random store key. Enabling nethsm on a deployment that already has data under a different key orphans that data, and a generated key is unrecoverable if the HSM is lost, so this must be set on purpose."
  type        = bool
  nullable    = false
  default     = false
}

variable "nethsm" {
  description = <<-EOT
    Opt-in: keep the store encryption key wrapped by an AES key on a NetHSM, so that, when
    the init step generates the key (generate_store_key), its plaintext is never in the
    Terraform state, the uploaded configuration or a disk. A key you supply as
    encryption_key is stored in plaintext in the state and passed to the init container.
    null keeps today's behaviour and encryption_key is then required.
      - address: host:port the containers can reach, such as host.docker.internal:8443.
      - ca_cert: PEM of the CA that signed the NetHSM's certificate; null uses the system
        trust. insecure skips the checks (needed for the self-signed test instance).
      - administrator_*: used once, by the init step, to create the AES key. The server
        gets the operator only. Usernames and passphrases must be printable characters
        without quotes or backslashes, because they are written to a curl config file.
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
    condition = var.nethsm == null ? true : nonsensitive(alltrue([
      for p in [
        var.nethsm.operator_passphrase, var.nethsm.administrator_passphrase,
        var.nethsm.operator_username, var.nethsm.administrator_username,
      ] : can(regex("^[^[:cntrl:]\"\\\\]+$", p))
    ]))
    error_message = "nethsm usernames and passphrases must not contain control characters, quotes or backslashes."
  }

  validation {
    condition     = var.nethsm == null ? true : nonsensitive(can(regex("^(\\[[0-9A-Fa-f:.]+\\]|[A-Za-z0-9.-]+):[0-9]{1,5}$", var.nethsm.address)))
    error_message = "nethsm.address must be host:port."
  }

  validation {
    condition     = var.nethsm == null ? true : nonsensitive(can(regex("^[A-Za-z0-9._-]{1,128}$", var.nethsm.key_id)))
    error_message = "nethsm.key_id must be letters, digits, dots, underscores and hyphens."
  }
}

variable "server_image_tag" {
  description = "Tag of the netbirdio/netbird-server image."
  type        = string
  nullable    = false
  default     = "0.85.1"
}

variable "dashboard_image_tag" {
  description = "Tag of the netbirdio/dashboard image."
  type        = string
  nullable    = false
  default     = "v2.102.1"
}

variable "network_name" {
  description = "Name of the network NetBird and Traefik share."
  type        = string
  nullable    = false
  default     = "netbird"

  validation {
    condition     = can(regex("^[A-Za-z0-9][A-Za-z0-9_.-]*$", var.network_name))
    error_message = "network_name must be letters, digits, dots, underscores and hyphens."
  }
}

variable "network_label" {
  description = "Key of the label put on the network (value \"managed\"), which marks it as owned by this module."
  type        = string
  nullable    = false

  validation {
    condition     = can(regex("^[A-Za-z0-9]([A-Za-z0-9._/-]*[A-Za-z0-9])?$", var.network_label))
    error_message = "network_label must be a label key such as com.example.netbird."
  }
}

variable "subnet" {
  description = "Subnet of the network. Traefik takes host number 10."
  type        = string
  nullable    = false

  validation {
    condition     = can(cidrhost(var.subnet, 10)) && !can(regex(":", var.subnet))
    error_message = "subnet must be an IPv4 CIDR with room for host number 10."
  }
}

variable "stun_port" {
  description = "UDP port of the STUN server, published on the host."
  type        = number
  nullable    = false
  default     = 3478

  validation {
    condition     = var.stun_port >= 1 && var.stun_port <= 65535 && floor(var.stun_port) == var.stun_port
    error_message = "stun_port must be a port number."
  }
}

variable "container_backend" {
  description = "Container backend: docker (the Docker API) or apple (Apple's container CLI, macOS). Apple has no extra host entries, so nethsm.address must resolve from inside the container there."
  type        = string
  nullable    = false
  default     = "docker"

  validation {
    condition     = contains(["docker", "apple"], var.container_backend)
    error_message = "container_backend must be docker or apple."
  }
}
