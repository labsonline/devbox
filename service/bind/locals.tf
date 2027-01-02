# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

locals {
  apple  = var.container_backend == "apple"
  bridge = var.network_mode == "bridge" || local.apple
  hsm    = nonsensitive(var.dnssec_hsm != null)

  # The tag without its digest names the derived image; a tag cannot contain "@".
  image_name = split("@", var.image_tag)[0]
  hsm_files  = local.hsm ? ["openssl.cnf", "hsm.pin", "p11nethsm.conf"] : []

  # The object is sensitive as a whole; these fields are not secrets.
  hsm_address      = try(nonsensitive(var.dnssec_hsm.nethsm.address), null)
  hsm_insecure     = try(nonsensitive(var.dnssec_hsm.nethsm.insecure), false)
  hsm_fingerprints = try(nonsensitive(var.dnssec_hsm.nethsm.sha256_fingerprints), [])

  hsm_config = local.hsm ? {
    "openssl.cnf" = file("${path.module}/files/openssl.cnf.tftpl")
    "hsm.pin"     = var.dnssec_hsm.nethsm.operator_passphrase
    "p11nethsm.conf" = templatefile("${path.module}/files/p11nethsm.conf.tftpl", {
      operator_username      = nonsensitive(var.dnssec_hsm.nethsm.operator_username)
      administrator_username = nonsensitive(var.dnssec_hsm.nethsm.administrator_username)
      address                = local.hsm_address
      insecure               = local.hsm_insecure
      fingerprints           = local.hsm_fingerprints
    })
  } : {}

  config = {
    "named.conf" = file("${path.module}/files/named.conf")
    "named.conf.options" = templatefile("${path.module}/files/named.conf.options.tftpl", {
      listen_on    = length(var.listen_addresses) == 0 ? "any;" : join(" ", [for a in concat(["127.0.0.1"], var.listen_addresses) : "${a};" if !strcontains(a, ":")])
      listen_on_v6 = length(var.listen_addresses) == 0 ? "any;" : join(" ", [for a in concat(["::1"], var.listen_addresses) : "${a};" if strcontains(a, ":")])
    })

    "named.conf.keys" = templatefile("${path.module}/files/named.conf.keys.tftpl", {
      tsig_grants  = var.tsig_grants
      tsig_secrets = var.tsig_secrets
    })

    "named.conf.dnssec" = local.hsm ? templatefile("${path.module}/files/named.conf.dnssec.tftpl", {
      algorithm    = nonsensitive(var.dnssec_hsm.algorithm)
      ksk_lifetime = nonsensitive(var.dnssec_hsm.ksk_lifetime)
      zsk_lifetime = nonsensitive(var.dnssec_hsm.zsk_lifetime)
    }) : "// DNSSEC signing with a NetHSM is not enabled.\n"

    "named.conf.local" = templatefile("${path.module}/files/named.conf.local.tftpl", {
      dnssec      = local.hsm
      zone        = var.zone
      tsig_grants = var.tsig_grants
      static_ns   = var.static_ns
    })

    "rndc.key" = templatefile("${path.module}/files/rndc.key.tftpl", {
      rndc_secret = var.rndc_secret
    })
  }

  zone_seed = templatefile("${path.module}/files/db.zone.tftpl", {
    zone        = var.zone
    default_ttl = var.default_ttl
    ns_ipv4     = var.ns_ipv4
    ns_ipv6     = var.ns_ipv6
  })
}
