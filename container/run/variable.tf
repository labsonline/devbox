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

variable "image" {
  description = "Image id (docker) or reference (apple): the image module's image_id output."
  type        = string
}

variable "platform" {
  type    = string
  default = null
}

variable "command" {
  type    = list(string)
  default = null
}

variable "entrypoint" {
  type    = list(string)
  default = null
}

variable "env" {
  description = "KEY=value entries."
  type        = list(string)
  default     = null
  sensitive   = true
}

variable "user" {
  type    = string
  default = null
}

variable "capabilities" {
  type = object({
    add  = optional(list(string))
    drop = optional(list(string))
  })
  default = null
}

variable "read_only" {
  type    = bool
  default = null
}

variable "tmpfs" {
  description = "Path to mount options."
  type        = map(string)
  default     = null
}

variable "volumes" {
  type = list(object({
    volume_name    = optional(string)
    host_path      = optional(string)
    container_path = string
    read_only      = optional(bool)
  }))
  default = []
}

variable "ports" {
  type = list(object({
    internal = number
    external = optional(number)
    ip       = optional(string)
    protocol = optional(string)
  }))
  default = []
}

variable "networks" {
  type = list(object({
    name         = string
    aliases      = optional(list(string))
    ipv4_address = optional(string)
  }))
  default = []
}

variable "network_mode" {
  description = "Docker only."
  type        = string
  default     = null
}

variable "labels" {
  type    = map(string)
  default = {}
}

variable "uploads" {
  description = "Files placed in the container before it starts."
  type = list(object({
    file       = string
    content    = string
    executable = optional(bool)
  }))
  default = []
}

variable "healthcheck" {
  type = object({
    test         = list(string)
    interval     = optional(string)
    timeout      = optional(string)
    retries      = optional(number)
    start_period = optional(string)
  })
  default = null
}

variable "must_run" {
  description = "False for one-shot containers that run to completion."
  type        = bool
  default     = null
}

variable "attach" {
  type    = bool
  default = null
}

variable "wait" {
  type    = bool
  default = null
}

variable "wait_timeout" {
  description = "Seconds to wait for the healthcheck."
  type        = number
  default     = null
}

# MARK: - Docker only

variable "restart" {
  type    = string
  default = null
}

variable "security_opts" {
  type    = list(string)
  default = null
}

variable "sysctls" {
  type    = map(string)
  default = null
}

variable "log_driver" {
  type    = string
  default = null
}

variable "log_opts" {
  type    = map(string)
  default = null
}

variable "group_add" {
  type    = list(string)
  default = null
}

variable "hosts" {
  description = "Extra /etc/hosts entries."
  type = list(object({
    host = string
    ip   = string
  }))
  default = []
}

variable "privileged" {
  type    = bool
  default = null
}
