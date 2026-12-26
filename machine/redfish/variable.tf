# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

variable "insecure_tls" {
  description = "Skip certificate and host name checks on the BMC's HTTPS endpoint. BMCs often ship a self-signed certificate; prefer installing a trusted one."
  type        = bool
  default     = false
}

variable "endpoint" {
  description = "BMC base URL, for example https://10.0.0.5. Use https: the credentials travel in a basic-auth header, and plain http only suits a BMC on an isolated management network (a warning is shown)."
  type        = string

  validation {
    # The port is optional; a missing one counts as valid.
    condition = try(
      tonumber(coalesce(regex("^https?://(?:\\[[0-9A-Fa-f:.]+\\]|[^/?#:@\\[\\]]+)(?::([0-9]+))?$", var.endpoint)[0], "443")) >= 1 &&
      tonumber(coalesce(regex("^https?://(?:\\[[0-9A-Fa-f:.]+\\]|[^/?#:@\\[\\]]+)(?::([0-9]+))?$", var.endpoint)[0], "443")) <= 65535,
      false,
    )
    error_message = "endpoint must be http(s)://host[:port] with a port of 1-65535 and no user, path, query or fragment."
  }
}

variable "username" {
  description = "BMC account with the right to manage virtual media and power."
  type        = string

  validation {
    condition     = trimspace(var.username) != ""
    error_message = "username must not be empty."
  }
}

variable "password" {
  description = "Password of the BMC account. Passed to the helper through the environment only."
  type        = string
  sensitive   = true

  validation {
    condition     = var.password != ""
    error_message = "password must not be empty."
  }
}

variable "seed_url" {
  description = "Optional cloud-init NoCloud image (FAT, volume label cidata) mounted as a floppy or USB stick next to the ISO. It must end in .img: BMCs choose the device type from the extension. The seed module builds one with seed_format = \"img\" (a 1.44 MB floppy). null or \"\" mounts nothing."
  type        = string
  default     = null

  validation {
    condition     = var.seed_url == null ? true : var.seed_url == "" || can(regex("^https?://[^/]+/.+\\.img$", var.seed_url))
    error_message = "seed_url must be null, empty or an http(s) URL that ends in .img."
  }
}

variable "seed_slot" {
  description = "VirtualMedia member Id for the seed image. null picks the first empty Floppy slot, then the first empty USBStick slot (an occupied one only when none is empty). Never the ISO's slot."
  type        = string
  default     = null

  validation {
    condition     = var.seed_slot == null ? true : trimspace(var.seed_slot) != ""
    error_message = "seed_slot must be null or a non-empty Id."
  }
}

variable "media_url" {
  description = "Installer ISO the BMC fetches itself. null or \"\" mounts no ISO: the host is still restarted, with the seed image when seed_url is set. A file path is not accepted. Redfish cannot pass kernel arguments, so the module does not change how the ISO boots; use the ISO as is, or one repackaged with its own GRUB arguments."
  type        = string
  default     = null

  validation {
    condition     = var.media_url == null ? true : var.media_url == "" || can(regex("^https?://[^/]+/.+", var.media_url))
    error_message = "media_url must be null, empty or an http(s) URL that includes a path, such as http://seed.lan/installer.iso."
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
  description = "Changing it runs the install again on the next apply, and nothing else does. The host must be powered off at that point, or power_off_before_install must be set: a running host is left alone, with a warning, because nothing here changes its boot order."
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
  description = "Opt-in alternative to phone_home_url, for hosts without cloud-init or with a static address: the apply waits until TCP port 22 on this host name or IP opens. Not deterministic with DHCP, and an installer that runs sshd can answer before the install is done. Not combinable with phone_home_url. null skips it."
  type        = string
  default     = null

  validation {
    condition = var.wait_for_host == null ? true : (
      can(regex("^[A-Za-z0-9.:-]+$", var.wait_for_host)) && !contains(["true", "false"], lower(var.wait_for_host))
    )
    error_message = "wait_for_host must be null, a host name or an IP address (not true or false)."
  }
}

variable "phone_home_url" {
  description = "Install-finished signal: an http://host:port/path URL this module listens on while it waits. End the path in an unguessable token (for example from random_id): the listener is unauthenticated, and phone_home_hostname must match too. Give the same URL to the seed module's phone_home_url; the installed system POSTs to it on first boot. host must be an address of this machine that the guest can reach (the VM network's bridge address). Only a fresh install sends it: a host that already has an OS never does, so leave this null when re-applying to an installed host. Not combinable with wait_for_host. null disables it."
  type        = string
  default     = null

  validation {
    condition = var.phone_home_url == null ? true : try(
      tonumber(regex("^http://[A-Za-z0-9.-]+:([0-9]+)/[^?#]*$", var.phone_home_url)[0]) >= 1 &&
      tonumber(regex("^http://[A-Za-z0-9.-]+:([0-9]+)/[^?#]*$", var.phone_home_url)[0]) <= 65535,
      false,
    )
    error_message = "phone_home_url must look like http://192.168.2.1:8123/node-1 (http, explicit port 1-65535, path)."
  }
}

variable "phone_home_hostname" {
  description = "Required with phone_home_url: only a phone-home from this host name counts (first label, case-insensitive). Use the seed module's hostname. The installed system makes its own instance id, so that is not checked. The listener is not authenticated, so also end phone_home_url in an unguessable token."
  type        = string
  default     = null

  validation {
    condition     = var.phone_home_hostname == null ? true : can(regex("^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$", var.phone_home_hostname))
    error_message = "phone_home_hostname must be a host name."
  }
}

variable "power_off_before_install" {
  description = "Force a running host off before the install mounts the media. Off by default, because an installed host that is on is normally left alone. The host loses unsaved state, so set it only when you mean to reinstall."
  type        = bool
  default     = false
}

variable "eject_after_install" {
  description = "Eject the ISO (and seed image) once phone_home_url is received or wait_for_host answers on port 22, so a later reboot cannot start the installer again. Without either there is no install-finished signal, so the module warns and leaves the media in place."
  type        = bool
  default     = true
}

variable "wait_timeout" {
  description = "Seconds, for power-on and for the install-finished signal (phone-home or SSH). Running out of time for the signal fails the apply when this run mounted media, since the install did not report back (the media stays mounted for inspection). When the host was left alone, because it was already on, it is only a warning, unless media from a failed install is still recorded as mounted: then every apply fails until the host is powered off and installed again."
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
