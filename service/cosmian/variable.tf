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
  description = "PEM content. CA must verify both the server and client certificates. Required when kms_enabled."
  type = object({
    ca          = string
    server_cert = string
    server_key  = string
    client_cert = string # CN=admin, the HSM admin
    client_key  = string
    auth_cert   = string # authentication server, SAN cosmian-auth and localhost
    auth_key    = string
  })
  default   = null
  sensitive = true
}

variable "token_pin" {
  description = "SoftHSM2 token PIN. Required when hsm_backend is softhsm2; fixed once the token exists. 6 to 255 printable characters without quotes, backslashes or spaces, because the PIN is written into the KMS configuration and the softhsm2-util arguments."
  type        = string
  default     = null
  sensitive   = true

  validation {
    condition     = var.token_pin == null || can(regex("^[!#-&(-\\[\\]-~]{6,255}$", nonsensitive(var.token_pin)))
    error_message = "token_pin must be 6 to 255 printable characters without quotes, backslashes or spaces."
  }
}

variable "p12_password" {
  description = "Password of the PKCS#12 bundles. Required when kms_enabled. 6 to 255 printable characters without quotes, backslashes or spaces, because it is written into the KMS configuration."
  type        = string
  default     = null
  sensitive   = true

  validation {
    condition     = var.p12_password == null || can(regex("^[!#-&(-\\[\\]-~]{6,255}$", nonsensitive(var.p12_password)))
    error_message = "p12_password must be 6 to 255 printable characters without quotes, backslashes or spaces."
  }
}

variable "hsm_backend" {
  description = "HSM behind the KMS: softhsm2 (a token inside the container) or nethsm (a Nitrokey NetHSM over the network; the PKCS#11 library is x86_64 only, so the container runs as linux/amd64)."
  type        = string
  default     = "softhsm2"

  validation {
    condition     = contains(["softhsm2", "nethsm"], var.hsm_backend)
    error_message = "hsm_backend must be softhsm2 or nethsm."
  }
}

variable "kms_enabled" {
  description = "false skips the KMS and its authentication server. With deploy_nethsm this is the nethsm-only mode: just a NetHSM test instance, for services such as bind and netbird."
  type        = bool
  default     = true
}

variable "deploy_nethsm" {
  description = "Run a NetHSM test instance (nitrokey/nethsm, amd64) and a provisioner that provisions and unlocks it. Its certificate is self-signed."
  type        = bool
  default     = false
}

variable "nethsm_image_tag" {
  description = "Tag of the nitrokey/nethsm image; Nitrokey publishes test images only. The default is the testing build of 2026-12-09, pinned by digest."
  type        = string
  default     = "testing@sha256:bec52964ca1e33efd16296c69e68ca1b2f8dbf58b8baa8aafb751416268ded90"
}

variable "nethsm_provisioner_image_tag" {
  type    = string
  default = "8.24.0"
}

variable "nethsm_port" {
  description = "Port of the test instance, published on 127.0.0.1 of the Docker host. Not 8443, which the kms-auth entrypoint publishes."
  type        = number
  default     = 8444
}

variable "expose_nethsm" {
  description = "Route nethsm.<domain_name> through Traefik to the test instance, which puts its admin API on Traefik's HTTPS port, published on every interface. Needs deploy_nethsm and domain_name."
  type        = bool
  nullable    = false
  default     = false
}

variable "nethsm" {
  description = <<-EOT
    NetHSM connection and credentials. Required for hsm_backend nethsm and deploy_nethsm.
      - address: host:port. Defaults to nethsm:8443 for the test instance.
      - sha256_fingerprints: pins of the server certificate; empty uses the system trust.
      - insecure: skip certificate checks. Must be set for the self-signed test instance.
      - operator_username, operator_passphrase: the HSM user of the KMS. The test instance
        provisioner always creates "operator".
      - administrator_passphrase, unlock_passphrase: the test instance's own secrets (at
        least 10 characters, no quotes or backslashes).
      - kek, kek_wrap_alg: an RSA key on the NetHSM that wraps stored keys, such as
        cosmian-kek (created by the provisioner). null stores keys unwrapped.
  EOT
  type = object({
    address                  = optional(string)
    sha256_fingerprints      = optional(list(string), [])
    insecure                 = optional(bool, false)
    operator_username        = optional(string, "operator")
    operator_passphrase      = string
    administrator_passphrase = optional(string)
    unlock_passphrase        = optional(string)
    kek                      = optional(string)
    kek_wrap_alg             = optional(string)
  })
  default   = null
  sensitive = true

  validation {
    condition = var.nethsm == null ? true : alltrue([
      for s in compact([var.nethsm.operator_passphrase, var.nethsm.administrator_passphrase, var.nethsm.unlock_passphrase]) :
      can(regex("^[!#-&(-?A-\\[\\]-~]{10,255}$", nonsensitive(s)))
    ])
    error_message = "NetHSM passphrases must be 10 to 255 printable characters without quotes, backslashes, spaces or @."
  }

  validation {
    condition     = var.nethsm == null ? true : try(var.nethsm.kek, null) == null ? true : can(regex("^[A-Za-z0-9_.:-]+$", nonsensitive(var.nethsm.kek)))
    error_message = "nethsm.kek must be a key name of letters, digits and _ . : -."
  }

  validation {
    condition     = var.nethsm == null ? true : can(regex("^[a-z0-9-]+$", nonsensitive(coalesce(try(var.nethsm.kek_wrap_alg, null), "unset"))))
    error_message = "nethsm.kek_wrap_alg must be a kebab-case algorithm name such as rsa-oaep-sha256."
  }
}

variable "domain_name" {
  description = "Set to route kms.<domain> through Traefik, and nethsm.<domain> with expose_nethsm."
  type        = string
  default     = null
}

variable "network_name" {
  description = "Docker network, required with domain_name."
  type        = string
  default     = "cosmian"
}

variable "network_label" {
  description = "Key of the label put on the Docker network (value \"managed\"), so Traefik can find it."
  type        = string
}

variable "container_backend" {
  description = "Container backend: docker (the Docker API) or apple (Apple's container CLI, macOS)."
  type        = string
  default     = "docker"

  validation {
    condition     = contains(["docker", "apple"], var.container_backend)
    error_message = "container_backend must be docker or apple."
  }
}
