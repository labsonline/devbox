# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

variable "zone" {
  description = "The zone BIND is authoritative for, such as example.com. Written into named.conf and the zone file."
  type        = string

  validation {
    condition     = can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", var.zone)) && try(length(var.zone) <= 253, false)
    error_message = "zone must be a lower-case domain name such as example.com."
  }
}

variable "ns_ipv4" {
  description = "IPv4 address of the name server, published as the zone's NS glue."
  type        = string

  validation {
    condition     = can(cidrnetmask("${var.ns_ipv4}/32"))
    error_message = "ns_ipv4 must be an IPv4 address."
  }
}

variable "ns_ipv6" {
  description = "IPv6 address of the name server. Empty publishes no AAAA record."
  type        = string
  nullable    = false
  default     = ""

  validation {
    condition     = var.ns_ipv6 == "" || can(cidrhost("${var.ns_ipv6}/128", 0))
    error_message = "ns_ipv6 must be an IPv6 address, or empty."
  }
}

variable "image_tag" {
  description = "Tag of the ubuntu/bind9 image, pinned to the index digest (tag@sha256:...). The tag part names the derived HSM image."
  type        = string
  nullable    = false
  default     = "9.20-26.04_edge@sha256:61f73ec71abb3e2bae4de676a4cce555337845faadc5593d05f35a39acd9d446"
}

variable "tsig_grants" {
  description = "TSIG key name => the record types that key may update (ANY for all). The defaults give Terraform and external-dns every type and cert-manager only TXT. Every key needs a secret in tsig_secrets. A key named externaldns may also transfer (AXFR) the whole zone, whatever its types."
  type        = map(list(string))
  nullable    = false
  default = {
    "terraform" = ["ANY"]
    externaldns = ["ANY"]
    certmanager = ["TXT"]
  }

  validation {
    condition     = alltrue([for name in keys(var.tsig_grants) : can(regex("^[a-z][a-z0-9-]{0,62}$", name))])
    error_message = "TSIG key names must be lower-case letters, digits and hyphens, starting with a letter."
  }

  validation {
    condition     = !contains(keys(var.tsig_grants), "rndc-key")
    error_message = "rndc-key is the control key of the health check and cannot also be a TSIG key."
  }

  validation {
    condition = alltrue([
      for types in values(var.tsig_grants) : try(length(types) > 0 && alltrue([
        for t in types : contains(["ANY", "A", "AAAA", "CAA", "CNAME", "DNAME", "DNSKEY", "DS", "HTTPS", "MX", "NAPTR", "NS", "PTR", "SRV", "SSHFP", "SVCB", "TLSA", "TXT"], t)
      ]), false)
    ])
    error_message = "each grant needs supported record types in upper case, such as A, CNAME or TXT, or ANY."
  }
}

variable "tsig_secrets" {
  description = "TSIG key name => base64 secret, one per key in tsig_grants (for example from tsig-keygen)."
  type        = map(string)
  nullable    = false
  sensitive   = true

  validation {
    condition     = nonsensitive(alltrue([for s in values(var.tsig_secrets) : length(s) > 0 && can(regex("^([A-Za-z0-9+/]{4})*([A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$", s))]))
    error_message = "every TSIG secret must be base64."
  }
}

variable "rndc_secret" {
  description = "Base64 secret of the rndc key the health check uses."
  type        = string
  sensitive   = true

  validation {
    condition     = nonsensitive(length(var.rndc_secret) > 0 && can(regex("^([A-Za-z0-9+/]{4})*([A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$", var.rndc_secret)))
    error_message = "rndc_secret must be base64."
  }
}

variable "default_ttl" {
  description = "Default TTL of the zone file, in seconds."
  type        = number
  nullable    = false
  default     = 300

  validation {
    condition     = var.default_ttl >= 1 && var.default_ttl <= 2147483647 && floor(var.default_ttl) == var.default_ttl
    error_message = "default_ttl must be a whole number of seconds."
  }
}

variable "static_ns" {
  description = "Subdomain of the zone => addresses of the DNS servers that answer for it."
  type        = map(list(string))
  nullable    = false
  default     = {}

  validation {
    condition     = alltrue([for servers in values(var.static_ns) : try(length(servers) > 0, false)])
    error_message = "each static_ns entry needs at least one server address"
  }

  validation {
    condition     = alltrue([for name in keys(var.static_ns) : can(regex("^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?(\\.[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*$", name))])
    error_message = "static_ns keys must be relative DNS names such as lab or lab.sub, without a trailing dot."
  }

  validation {
    condition = alltrue([
      for servers in values(var.static_ns) : try(alltrue([
        for s in servers : can(cidrhost("${s}/${strcontains(s, ":") ? 128 : 32}", 0))
      ]), false)
    ])
    error_message = "static_ns servers must be IPv4 or IPv6 addresses."
  }
}

variable "network_mode" {
  description = "host, or bridge (Docker Desktop). In host mode the container runs as a non-root user with every capability dropped, so the Docker host must let it bind port 53: set net.ipv4.ip_unprivileged_port_start=53 (or lower) on a Linux host. Bridge mode sets that sysctl inside the container and publishes the port."
  type        = string
  nullable    = false
  default     = "host"

  validation {
    condition     = contains(["host", "bridge"], var.network_mode)
    error_message = "network_mode must be host or bridge"
  }
}

variable "publish_port" {
  description = "Host port that publishes DNS in bridge mode, and always on the apple backend. Something on the Mac can already listen on port 53 on every address (on some Macs mDNSResponder does, see `sudo lsof -nP -i :53`), which makes publishing 53 fail on any address: free it, or pick another port such as 5300 and point clients at it."
  type        = number
  nullable    = false
  default     = 53

  validation {
    condition     = var.publish_port >= 1 && var.publish_port <= 65535 && floor(var.publish_port) == var.publish_port
    error_message = "publish_port must be an integer from 1 to 65535."
  }
}

variable "publish_address" {
  description = "Host address that publishes publish_port in bridge mode, and always on the apple backend. Keep it on loopback or a trusted interface: every published connection reaches BIND from the Docker gateway, which allow-recursion trusts, so 0.0.0.0 makes an open recursive resolver."
  type        = string
  nullable    = false
  default     = "127.0.0.1"

  validation {
    condition     = can(cidrhost("${var.publish_address}/32", 0)) || can(cidrhost("${var.publish_address}/128", 0))
    error_message = "publish_address must be an IPv4 or IPv6 address."
  }
}

variable "dnssec_hsm" {
  description = <<-EOT
    Opt-in DNSSEC signing with keys held on a NetHSM. null leaves the zone unsigned.
    Builds an amd64 image of BIND with the OpenSSL pkcs11 provider and the NetHSM PKCS#11
    library. BIND creates its keys on the NetHSM, which needs the Administrator.
      - nethsm.address: host:port the container can reach, such as host.docker.internal:8443.
      - nethsm.sha256_fingerprints, nethsm.insecure: certificate pins, or skip the checks
        (needed for the self-signed test instance).
      - algorithm: a BIND key algorithm name; lifetimes are durations or "unlimited". Both
        lifetimes default to unlimited, so keys never roll over by themselves.
    The Administrator passphrase stays in the long-running container's environment, because
    BIND creates the keys on the NetHSM itself; anyone who can inspect the container sees it.
    The DS record to publish at the parent is not output; read it from the zone with
    dnssec-dsfromkey.
  EOT
  type = object({
    nethsm = object({
      address                  = string
      sha256_fingerprints      = optional(list(string), [])
      insecure                 = optional(bool, false)
      operator_username        = optional(string, "operator")
      operator_passphrase      = string
      administrator_username   = optional(string, "admin")
      administrator_passphrase = string
    })
    algorithm    = optional(string, "ecdsap256sha256")
    ksk_lifetime = optional(string, "unlimited")
    zsk_lifetime = optional(string, "unlimited")
  })
  default   = null
  sensitive = true

  validation {
    condition     = var.dnssec_hsm == null ? true : contains(["rsasha256", "rsasha512", "ecdsap256sha256", "ecdsap384sha384", "ed25519", "ed448"], nonsensitive(var.dnssec_hsm.algorithm))
    error_message = "dnssec_hsm.algorithm must be rsasha256, rsasha512, ecdsap256sha256, ecdsap384sha384, ed25519 or ed448."
  }

  validation {
    condition = var.dnssec_hsm == null ? true : alltrue([
      for l in [nonsensitive(var.dnssec_hsm.ksk_lifetime), nonsensitive(var.dnssec_hsm.zsk_lifetime)] :
      can(regex("^(unlimited|P([0-9]+Y)?([0-9]+M)?([0-9]+W)?([0-9]+D)?(T([0-9]+H)?([0-9]+M)?([0-9]+S)?)?|[0-9]+[smhdw]?)$", l)) && !can(regex("[PT]$", l))
    ])
    error_message = "dnssec_hsm lifetimes must be \"unlimited\", an ISO 8601 duration such as P1Y, or a number with an optional unit (s, m, h, d or w) such as 30d."
  }
}

variable "hsm_ubuntu_tag" {
  description = "Ubuntu release the pkcs11 provider is taken from; it must match the one image_tag is built on."
  type        = string
  nullable    = false
  default     = "26.04"
}

variable "container_backend" {
  description = "Container backend: docker (the Docker API) or apple (Apple's container CLI, macOS). Apple has no host networking, so network_mode is ignored there and publish_port is published."
  type        = string
  nullable    = false
  default     = "docker"

  validation {
    condition     = contains(["docker", "apple"], var.container_backend)
    error_message = "container_backend must be docker or apple."
  }
}

variable "listen_addresses" {
  description = "IPv4 and IPv6 addresses BIND answers on, besides loopback. Empty listens on every address. In bridge mode and on the apple backend these are the container's own addresses, so leave it empty there."
  type        = list(string)
  nullable    = false
  default     = []

  validation {
    condition     = alltrue([for a in var.listen_addresses : can(cidrhost("${a}/${strcontains(a, ":") ? 128 : 32}", 0))])
    error_message = "listen_addresses must be IPv4 or IPv6 addresses."
  }
}
