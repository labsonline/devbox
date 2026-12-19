# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

variable "insecure_tls" {
  type    = bool
  default = false
}

variable "endpoint" {
  description = "BMC base URL, for example https://10.0.0.5."
  type        = string

  validation {
    condition     = can(regex("^https?://[^/?#]+$", var.endpoint))
    error_message = "endpoint must be http(s)://host[:port] with no path, query or fragment."
  }
}

variable "username" {
  type = string

  validation {
    condition     = trimspace(var.username) != ""
    error_message = "username must not be empty."
  }
}

variable "password" {
  type      = string
  sensitive = true

  validation {
    condition     = var.password != ""
    error_message = "password must not be empty."
  }
}

variable "seed_url" {
  description = "Optional cloud-init NoCloud image (FAT, volume label cidata) mounted as a floppy or USB stick next to the ISO. It must end in .img: BMCs choose the device type from the extension. null mounts nothing."
  type        = string
  default     = null

  validation {
    condition     = var.seed_url == null ? true : can(regex("^https?://[^/]+/.+\\.img$", var.seed_url))
    error_message = "seed_url must be null or an http(s) URL that ends in .img."
  }
}

variable "seed_slot" {
  description = "VirtualMedia member Id for the seed image. null picks the first free Floppy slot, then the first free USBStick slot. Never the ISO's slot."
  type        = string
  default     = null

  validation {
    condition     = var.seed_slot == null ? true : trimspace(var.seed_slot) != ""
    error_message = "seed_slot must be null or a non-empty Id."
  }
}

variable "media_url" {
  description = "Installer ISO the BMC fetches itself. Redfish cannot pass kernel arguments, so the module does not change how the ISO boots; use the ISO as is, or one repackaged with its own GRUB arguments."
  type        = string

  validation {
    condition     = can(regex("^https?://[^/]+/.+", var.media_url))
    error_message = "media_url must be an http(s) URL that includes a path, such as http://seed.lan/installer.iso."
  }
}

variable "media_slot" {
  description = "VirtualMedia member Id. null picks the first slot that supports CD or DVD."
  type        = string
  default     = null

  validation {
    condition     = var.media_slot == null ? true : trimspace(var.media_slot) != ""
    error_message = "media_slot must be null or a non-empty Id."
  }
}

variable "reinstall_token" {
  description = "Changing it is the only thing that reinstalls the host."
  type        = string
  default     = "1"

  validation {
    condition     = trimspace(var.reinstall_token) != ""
    error_message = "reinstall_token must not be empty."
  }
}

variable "system_id" {
  description = "Redfish system Id or Name (for example the libvirt domain name). null uses the only system and fails if there are several."
  type        = string
  default     = null

  validation {
    condition     = var.system_id == null ? true : trimspace(var.system_id) != ""
    error_message = "system_id must be null or a non-empty Id."
  }
}

variable "boot_mode" {
  description = "UEFI or Legacy, sent with the one-time boot override. null omits it; some BMCs require it."
  type        = string
  default     = null

  validation {
    condition     = var.boot_mode == null ? true : contains(["UEFI", "Legacy"], var.boot_mode)
    error_message = "boot_mode must be \"UEFI\", \"Legacy\" or null."
  }
}

variable "reset_type" {
  description = "Falls back to what the BMC allows. An off host gets On. PowerCycle is emulated as ForceOff then On when the BMC lacks it. That needs a BMC that stays reachable while the host is off: a sushy-tools bound to a vmnet address that disappears with the last running VM cannot send the On."
  type        = string
  default     = "ForceRestart"

  validation {
    condition     = contains(["ForceRestart", "GracefulRestart", "PowerCycle"], var.reset_type)
    error_message = "reset_type must be ForceRestart, GracefulRestart or PowerCycle."
  }
}

variable "wait_for_host" {
  description = "Host name or IP whose TCP port 22 must open before the apply finishes. null skips the wait."
  type        = string
  default     = null

  validation {
    condition = var.wait_for_host == null ? true : (
      can(regex("^[A-Za-z0-9.:-]+$", var.wait_for_host)) && !contains(["true", "false"], lower(var.wait_for_host))
    )
    error_message = "wait_for_host must be null, a host name or an IP address (not true or false)."
  }
}

variable "wait_timeout" {
  description = "Seconds, for power-on and the SSH wait."
  type        = number
  default     = 900

  validation {
    condition     = var.wait_timeout >= 30 && var.wait_timeout <= 7200
    error_message = "wait_timeout must be between 30 and 7200 seconds."
  }
}

variable "request_timeout" {
  description = "Seconds to wait for each Redfish request. Raise it for slow BMCs such as sushy-tools listing many libvirt domains. Power actions always get at least 120."
  type        = number
  default     = 30

  validation {
    condition     = var.request_timeout >= 5 && var.request_timeout <= 300
    error_message = "request_timeout must be between 5 and 300 seconds."
  }
}
