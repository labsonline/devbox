# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

variable "backend" {
  description = "Container backend: docker (Docker API) or apple (Apple container CLI)."
  type        = string
  default     = "docker"

  validation {
    condition     = contains(["docker", "apple"], var.backend)
    error_message = "backend must be docker or apple."
  }
}

variable "name" {
  type = string
}

variable "labels" {
  type    = map(string)
  default = {}
}

variable "ipam_config" {
  description = "Address pools; apple only honours the first subnet."
  type = list(object({
    subnet      = optional(string)
    gateway     = optional(string)
    ip_range    = optional(string)
    aux_address = optional(map(string))
  }))
  default = []
}
