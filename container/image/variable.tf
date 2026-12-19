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
  description = "Image reference (the tag, when built)."
  type        = string
}

variable "platform" {
  type    = string
  default = null
}

variable "keep_locally" {
  description = "Keep the image when the resource is destroyed."
  type        = bool
  default     = null
}

variable "build" {
  description = "Build from a local context instead of pulling."
  type = object({
    context    = string
    target     = optional(string)
    platform   = optional(string)
    build_args = optional(map(string))
  })
  default = null
}

variable "triggers" {
  description = "Rebuild when any value changes."
  type        = map(string)
  default     = null
}
