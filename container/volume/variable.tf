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
  description = "uid:gid that owns the volume root. New volumes are root-owned; the owner is applied with chown_image, by the docker CLI on Docker (once) and by the apple driver on every apply."
  type        = string
  default     = null
}

variable "chown_image" {
  description = "Image used for the ownership change."
  type        = string
  default     = "docker.io/library/busybox:1.38.0"
}
