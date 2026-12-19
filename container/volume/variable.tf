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

variable "owner" {
  description = "uid:gid that owns a new volume (apple volumes are created root-owned)."
  type        = string
  default     = null
}

variable "chown_image" {
  description = "Image used for the one-time ownership change on apple."
  type        = string
  default     = "docker.io/library/busybox:1.38.0"
}
