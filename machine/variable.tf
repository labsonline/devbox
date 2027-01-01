# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

variable "mode" {
  description = "\"autoinstall\" renders Subiquity autoinstall user-data (bare metal or installer ISO). \"cloud-init\" renders plain cloud-config for a cloud image."
  type        = string
  default     = "cloud-init"

  validation {
    condition     = contains(["autoinstall", "cloud-init"], var.mode)
    error_message = "mode must be \"autoinstall\" or \"cloud-init\"."
  }
}

variable "output_dir" {
  description = "Directory that receives user-data, meta-data and network-config. Created if missing; the built seed goes to seed_dir."
  type        = string

  validation {
    condition     = trimspace(var.output_dir) != ""
    error_message = "output_dir must be a directory path."
  }
}

variable "seed_dir" {
  description = "Directory that receives the built seed (<seed_name>.iso or <seed_name>.img). null puts it in the parent of output_dir, so serving output_dir does not publish the seed. user-data still holds the rescue hash and the SSH keys, so serve it only on a network you trust."
  type        = string
  default     = null

  validation {
    condition     = var.seed_dir == null ? true : trimspace(var.seed_dir) != ""
    error_message = "seed_dir must be a directory path, or null for the default."
  }
}

variable "seed_name" {
  description = "File name of the built seed without its extension, which follows seed_format: <seed_name>.iso or <seed_name>.img."
  type        = string
  default     = "seed"

  validation {
    condition     = can(regex("^[A-Za-z0-9][A-Za-z0-9._-]*$", var.seed_name))
    error_message = "seed_name must be a file name of letters, digits, . _ and -, starting with a letter or digit."
  }
}

variable "hostname" {
  type = string

  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", var.hostname))
    error_message = "hostname must be a single DNS label."
  }
}

variable "domain" {
  description = "Domain for the FQDN and the DOMAIN_NAME entry in /etc/environment."
  type        = string

  validation {
    condition     = can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?[.])+[a-z]([a-z0-9-]{0,61}[a-z0-9])?$", var.domain))
    error_message = "domain must be a lowercase DNS name such as lab.example.com."
  }
}

variable "rescue_password_hash" {
  description = "sha512crypt hash (openssl passwd -6) for the rescue user. Never a plain password."
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[$]6[$](rounds=[0-9]+[$])?[./0-9A-Za-z]+[$][./0-9A-Za-z]{86}$", var.rescue_password_hash))
    error_message = "rescue_password_hash must be a sha512crypt ($6$) hash."
  }
}

variable "ssh_authorized_keys" {
  description = "Public keys for the admin user, one per entry: type, key and an optional comment, without authorized_keys options."
  type        = list(string)

  validation {
    condition = length(var.ssh_authorized_keys) > 0 && alltrue([
      for k in var.ssh_authorized_keys : can(regex("^(ssh-|ecdsa-|sk-)[^ ]+ [A-Za-z0-9+/]+={0,2}([ \t][^\r\n]*)?$", trimspace(k)))
    ])
    error_message = "At least one SSH public key is required, and every entry must be one: the admin account has no password."
  }
}

variable "user_groups" {
  description = "Supplementary groups of the admin user."
  type        = list(string)
  default     = ["adm", "cdrom", "sudo", "dip", "plugdev", "lxd"]
}

variable "install_disk" {
  description = "Autoinstall only: target disk, for example /dev/nvme0n1."
  type        = string
  default     = null

  validation {
    condition     = var.install_disk == null ? true : can(regex("^/dev/[A-Za-z0-9/_.-]+$", var.install_disk))
    error_message = "install_disk must be a device path such as /dev/nvme0n1."
  }
}

variable "storage_layout" {
  description = "Autoinstall only: \"direct\" (plain partitions), \"lvm\" (adds sizing-policy all) or \"zfs\" (ZFS on root, Subiquity's zfs layout)."
  type        = string
  default     = "direct"

  validation {
    condition     = contains(["direct", "lvm", "zfs"], var.storage_layout)
    error_message = "storage_layout must be \"direct\", \"lvm\" or \"zfs\"."
  }
}

variable "reset_partition" {
  description = "Autoinstall only: size of the reset partition."
  type        = string
  default     = "8G"
}

variable "data_disk" {
  description = "A second disk for the openebs-vg volume group. In autoinstall mode it is wiped (wipefs --all) during the install and must differ from install_disk. In cloud-init mode it is claimed on first boot only when blank, and never wiped: a disk that holds anything is left alone and cloud-init reports an error. null skips it."
  type        = string
  default     = null

  validation {
    condition     = var.data_disk == null ? true : can(regex("^/dev/[A-Za-z0-9/_.-]+$", var.data_disk))
    error_message = "data_disk must be a device path such as /dev/sdb."
  }
}

variable "kernel_flavor" {
  description = "Autoinstall only: for example \"hwe\". null keeps the default kernel."
  type        = string
  default     = null
}

variable "ca_certificates" {
  description = "Name to PEM. Each is installed as /usr/local/share/ca-certificates/<name>.crt. Empty skips the files and update-ca-certificates."
  type        = map(string)
  default     = {}

  validation {
    condition = alltrue([
      for name, pem in var.ca_certificates :
      can(regex("^[a-z0-9._-]+$", name)) && startswith(trimspace(pem), "-----BEGIN CERTIFICATE-----")
    ])
    error_message = "ca_certificates keys must be lowercase file names and values PEM certificates."
  }
}

variable "packages" {
  type = list(string)
  default = [
    "apparmor", "apt-transport-https", "ca-certificates", "cloud-init", "conntrack",
    "cron", "curl", "git", "gnupg", "gnupg-agent", "libseccomp2", "net-tools", "openssl",
    "python3", "python3-pip", "qemu-guest-agent", "software-properties-common",
    "util-linux", "vim", "wget",
  ]
}

variable "extra_packages" {
  type    = list(string)
  default = []
}

variable "install_docker" {
  description = "Add Docker's apt repository, install docker-ce, and put admin in the docker group (the Docker provider connects as admin over SSH)."
  type        = bool
  default     = false
}

variable "docker_apt_key_id" {
  description = "Fingerprint of Docker's apt signing key."
  type        = string
  default     = "9DC858229FC7DD38854AE2D88D81803C0EBFCD88"
}

variable "sysctls" {
  description = "Written to /etc/sysctl.d/99-seed.conf. Empty skips the file. A host that runs service/bind with network_mode = \"host\" needs { \"net.ipv4.ip_unprivileged_port_start\" = \"53\" }, which lets every unprivileged user bind ports 53 and up."
  type        = map(string)
  default     = {}

  validation {
    condition     = alltrue([for k, val in var.sysctls : can(regex("^[a-z0-9_.-]+$", k)) && can(regex("^[^\\n\\r]*$", val))])
    error_message = "sysctls keys must be sysctl names and values must be single-line."
  }
}

variable "network_devices" {
  description = <<-EOT
    Netplan devices keyed by device name, rendered to network-config (and to
    autoinstall.network in autoinstall mode). type is one of ethernet, wifi, bond,
    bridge or vlan:
      - ethernet: mac is required; the device is matched by it and renamed to the key.
      - wifi: mac and at least one access_points entry are required; regulatory_domain
        is a two-letter country code.
      - bond, bridge: interfaces lists member devices (keys of this map); bond and
        bridge carry the type-specific parameters.
      - vlan: id and link (a key of this map) are required.
    optional marks a device that boot does not wait for. Routing tables and
    routing policies go in network_policy.
    Addressing (dhcp4, dhcp6, addresses, gateway4, gateway6, routes, nameservers,
    search) is optional on every type and omitted from the output when unset.
    Empty means no network-config, unless network_config is set.

    Wi-Fi passwords end up in network-config and user-data (both written 0600) and
    in state. Pass them as sensitive values (sensitive(...) or a sensitive variable)
    to keep them out of plan output.
  EOT
  type = map(object({
    type       = string
    mac        = optional(string)
    interfaces = optional(list(string), [])
    link       = optional(string)
    id         = optional(number)

    regulatory_domain = optional(string)
    access_points = optional(map(object({
      password = optional(string)
      mode     = optional(string)
      bssid    = optional(string)
      band     = optional(string)
      channel  = optional(number)
      hidden   = optional(bool)
      auth = optional(object({
        key_management      = string
        method              = optional(string)
        identity            = optional(string)
        anonymous_identity  = optional(string)
        password            = optional(string)
        ca_certificate      = optional(string)
        client_certificate  = optional(string)
        client_key          = optional(string)
        client_key_password = optional(string)
      }))
    })), {})

    dhcp4     = optional(bool)
    dhcp6     = optional(bool)
    accept_ra = optional(bool)
    optional  = optional(bool)
    mtu       = optional(number)
    addresses = optional(list(string), [])
    gateway4  = optional(string)
    gateway6  = optional(string)
    routes = optional(list(object({
      to      = string
      via     = optional(string)
      metric  = optional(number)
      on_link = optional(bool)
    })), [])
    nameservers = optional(list(string), [])
    search      = optional(list(string), [])

    bond = optional(object({
      mode                 = optional(string)
      lacp_rate            = optional(string)
      mii_monitor_interval = optional(number)
      transmit_hash_policy = optional(string)
      primary              = optional(string)
    }))
    bridge = optional(object({
      stp           = optional(bool)
      forward_delay = optional(number)
    }))
  }))
  default = {}

  validation {
    condition     = alltrue([for d in values(var.network_devices) : contains(["ethernet", "wifi", "bond", "bridge", "vlan"], d.type)])
    error_message = "network_devices type must be ethernet, wifi, bond, bridge or vlan."
  }

  validation {
    condition = alltrue([
      for d in values(var.network_devices) :
      d.type == "ethernet" ? d.mac != null :
      d.type == "wifi" ? (d.mac != null && length(d.access_points) > 0) :
      d.type == "vlan" ? (d.id != null && d.link != null) :
      length(d.interfaces) > 0
    ])
    error_message = "ethernet needs mac, wifi needs mac and access_points, vlan needs id and link, bond and bridge need interfaces."
  }

  validation {
    condition = alltrue([
      for d in values(var.network_devices) :
      contains(["ethernet", "wifi"], d.type) ? (d.mac == null ? true : can(regex("^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$", d.mac))) :
      d.type == "vlan" ? (d.id == null ? true : d.id >= 1 && d.id <= 4094 && floor(d.id) == d.id) :
      true
    ])
    error_message = "mac must look like aa:bb:cc:dd:ee:ff, and a vlan id must be an integer from 1 to 4094."
  }

  validation {
    # nonsensitive: access point passwords are secrets, and a validation result must not be marked.
    condition = nonsensitive(alltrue(flatten([
      for d in values(var.network_devices) : [
        for ap in values(d.access_points) : [
          ap.mode == null || contains(["infrastructure", "ap", "adhoc"], ap.mode),
          ap.band == null || contains(["5GHz", "2.4GHz"], ap.band),
          ap.auth == null || contains(["none", "psk", "eap", "eap-sha256", "eap-suite-b-192", "sae", "802.1x"], ap.auth.key_management),
          ap.password == null || ap.auth == null,
        ]
      ]
    ])))
    error_message = "access_points: mode is infrastructure, ap or adhoc; band is 5GHz or 2.4GHz; auth.key_management is a netplan key-management value; set password or auth, not both."
  }

  validation {
    condition = alltrue(flatten([
      for name, d in var.network_devices : [
        for ref in concat(d.interfaces, d.link == null ? [] : [d.link]) :
        ref != name && try(
          !contains(var.network_devices[ref].interfaces, name) && var.network_devices[ref].link != name,
          false,
        )
      ]
    ]))
    error_message = "interfaces and link must name other devices in network_devices, and two devices must not name each other."
  }
}

variable "network_policy" {
  description = <<-EOT
    Policy routing keyed by device name, which must be a key of network_devices.
    It is written to /etc/netplan/90-policy.yaml on the installed system and
    applied with netplan apply on the first boot, so the installer does not use
    it: keep the routes the installer needs in network_devices.
  EOT
  type = map(object({
    routing_policy = optional(list(object({
      from     = optional(string)
      to       = optional(string)
      table    = number
      priority = optional(number)
    })), [])
    routes = optional(list(object({
      to      = string
      via     = optional(string)
      table   = optional(number)
      metric  = optional(number)
      on_link = optional(bool)
      scope   = optional(string)
    })), [])
  }))
  default  = {}
  nullable = false

  validation {
    condition = alltrue([
      for d in values(var.network_policy) : length(d.routing_policy) + length(d.routes) > 0
    ])
    error_message = "Each network_policy entry needs routing_policy or routes."
  }

  validation {
    condition = alltrue(flatten([
      for d in values(var.network_policy) : [for p in d.routing_policy : p.from != null || p.to != null]
    ]))
    error_message = "Each routing_policy rule needs from or to."
  }

  validation {
    condition = alltrue(flatten([
      for d in values(var.network_policy) : [
        for r in d.routes : r.scope == null ? true : contains(["global", "link", "host"], r.scope)
      ]
    ]))
    error_message = "A route scope must be global, link or host."
  }
}

variable "network_config" {
  description = "Raw netplan v2 YAML, for anything network_devices cannot express (tunnels, dummy devices, match rules). Overrides network_devices; set only one. A top-level \"network:\" wrapper is accepted and removed. May hold Wi-Fi secrets: pass it as a sensitive value."
  type        = string
  default     = null

  validation {
    # nonsensitive: the value may carry a Wi-Fi secret, and a validation result must not be marked.
    # The check is on the netplan mapping itself, after the optional "network:" wrapper is removed.
    condition = var.network_config == null ? true : nonsensitive(try(
      can(keys(try(yamldecode(var.network_config).network, yamldecode(var.network_config)))) &&
      try(yamldecode(var.network_config).network, yamldecode(var.network_config)).version == 2,
      false
    ))
    error_message = "network_config must be a netplan mapping with version: 2, optionally under a top-level \"network:\" key."
  }
}

variable "phone_home_url" {
  description = <<-EOT
    URL the installed system POSTs to on its first boot (cloud-init phone_home: instance_id,
    hostname and fqdn). A listener on the host, such as the redfish module's phone_home_url,
    uses it as the signal that the install finished, with no guessing of the guest's address.
    The guest must be able to reach it, so use an address of the host on the VM's network.
    null skips it.
  EOT
  type        = string
  default     = null

  validation {
    condition     = var.phone_home_url == null ? true : can(regex("^https?://[^/]+/.*$", var.phone_home_url))
    error_message = "phone_home_url must be an http(s) URL with a path."
  }
}

variable "ntp_pools" {
  description = "FallbackNTP of systemd-timesyncd, used when ntp_servers is empty or unreachable."
  type        = list(string)
  default     = ["0.ca.pool.ntp.org", "1.ca.pool.ntp.org", "2.ca.pool.ntp.org", "3.ca.pool.ntp.org"]

  validation {
    condition     = alltrue([for s in var.ntp_pools : can(regex("^[A-Za-z0-9.:_%-]+$", s))])
    error_message = "ntp_pools entries must be host names or IP addresses without spaces."
  }
}

variable "timezone" {
  type    = string
  default = "Etc/UTC"
}

variable "locale" {
  type    = string
  default = "en_CA"
}

variable "keyboard_layout" {
  type    = string
  default = "us"
}

variable "seed_format" {
  description = <<-EOT
    Also build the seed as one file (volume label cidata) in seed_dir: iso (<seed_name>.iso, ISO 9660) or img (<seed_name>.img, a 1.44 MB FAT12 floppy). null builds nothing.
      - iso: an ISO 9660 image for a VM or virtual CD. Needs xorriso, mkisofs, genisoimage or hdiutil.
      - img: a 1.44 MB FAT12 floppy image for a BMC's virtual floppy (for example iLO). Needs mformat and
        mcopy from mtools, or hdiutil on macOS. The build fails when user-data, meta-data and network-config
        do not fit in 1440 KiB.
  EOT
  type        = string
  default     = null

  validation {
    condition     = var.seed_format == null || contains(["iso", "img"], coalesce(var.seed_format, "iso"))
    error_message = "seed_format must be null, iso or img."
  }
}

# MARK: - ssh

variable "ssh_deny_extra_users" {
  description = "Names added to sshd DenyUsers. ubuntu and rescue are always denied and cannot be removed."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for u in var.ssh_deny_extra_users : can(regex("^[a-z_][a-z0-9_-]{0,31}$", u))])
    error_message = "ssh_deny_extra_users entries must be Unix user names."
  }
}

variable "ssh_ca_public_key" {
  description = "SSH CA public key (ssh-keygen -f ca): installed as /etc/ssh/ca.pem and trusted for user certificates. null skips it."
  type        = string
  default     = null

  validation {
    condition     = var.ssh_ca_public_key == null ? true : can(regex("^(ssh-|ecdsa-|sk-)[^ ]+ [A-Za-z0-9+/=]+", trimspace(var.ssh_ca_public_key)))
    error_message = "ssh_ca_public_key must be an SSH public key line (ssh-rsa, ssh-ed25519, ecdsa-..., sk-...)."
  }
}

variable "ssh_listen" {
  description = "Opt-in sshd listen configuration (10-net.conf). port defaults to 22; addresses are IPv4 or IPv6, and empty listens on all. null leaves sshd as shipped."
  type = object({
    port      = optional(number, 22)
    addresses = optional(list(string), [])
  })
  default = null

  validation {
    condition     = var.ssh_listen == null ? true : floor(var.ssh_listen.port) == var.ssh_listen.port && var.ssh_listen.port >= 1 && var.ssh_listen.port <= 65535
    error_message = "ssh_listen.port must be an integer between 1 and 65535."
  }

  validation {
    condition = var.ssh_listen == null ? true : alltrue([
      for a in var.ssh_listen.addresses : can(cidrhost("${a}/${strcontains(a, ":") ? 128 : 32}", 0))
    ])
    error_message = "ssh_listen.addresses must be IPv4 or IPv6 addresses."
  }
}

# MARK: - systemd

variable "dns_servers" {
  description = "DNS of systemd-resolved. Empty leaves it unset."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for s in var.dns_servers : can(regex("^[A-Za-z0-9.:_%-]+$", s))])
    error_message = "dns_servers entries must be host names or IP addresses without spaces."
  }
}

variable "dns_fallback_servers" {
  description = "FallbackDNS of systemd-resolved."
  type        = list(string)
  default     = ["1.1.1.1", "9.9.9.9", "2606:4700:4700::1111", "2620:fe::9"]

  validation {
    condition     = alltrue([for s in var.dns_fallback_servers : can(regex("^[A-Za-z0-9.:_%-]+$", s))])
    error_message = "dns_fallback_servers entries must be host names or IP addresses without spaces."
  }
}

variable "dns_domains" {
  description = "Extra Domains of systemd-resolved. ~local and the domain are always set."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for s in var.dns_domains : can(regex("^~?[A-Za-z0-9._-]+$", s))])
    error_message = "dns_domains entries must be DNS names, optionally with a leading ~."
  }
}

variable "ntp_servers" {
  description = "NTP of systemd-timesyncd. Empty leaves it unset, so ntp_pools apply."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for s in var.ntp_servers : can(regex("^[A-Za-z0-9.:_%-]+$", s))])
    error_message = "ntp_servers entries must be host names or IP addresses without spaces."
  }
}

variable "systemd_manager" {
  description = "[Manager] settings written to /etc/systemd/system.conf.d/90-seed.conf. Empty skips the file."
  type        = map(string)
  default = {
    DefaultCPUAccounting    = "yes"
    DefaultMemoryAccounting = "yes"
    DefaultIOAccounting     = "yes"
    DefaultTasksAccounting  = "yes"
  }
}

variable "media_host" {
  description = "Opt in: mount the hypervisor's host share (9p, tag hostshare) on /media/host through an automount."
  type        = bool
  default     = false
}

variable "media_rosetta" {
  description = "Opt in: mount Rosetta (virtiofs, tag rosetta) on /media/rosetta through an automount."
  type        = bool
  default     = false
}
