# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

resource "tls_private_key" "account" {
  algorithm   = "ECDSA"
  ecdsa_curve = "P256"
}

resource "acme_registration" "this" {
  account_key_pem = tls_private_key.account.private_key_pem
  email_address   = var.email
}

resource "acme_certificate" "wildcard" {
  account_key_pem           = acme_registration.this.account_key_pem
  common_name               = var.domain_name
  subject_alternative_names = ["*.${var.domain_name}"]
  key_type                  = "P256"
  min_days_remaining        = var.min_days_remaining
  recursive_nameservers     = var.recursive_nameservers
  pre_check_delay           = var.pre_check_delay

  dns_challenge {
    provider = var.dns_provider
    config   = local.dns_config[var.dns_provider]
  }

  lifecycle {
    precondition {
      # An empty or blank string is not null, and would only fail in lego after the CA was contacted.
      condition = (var.dns_provider == "cloudflare"
        ? try(length(trimspace(var.cloudflare_api_token)) > 0, false)
      : try(length(var.dns_server) > 0 && length(trimspace(var.tsig_secret)) > 0, false))
      error_message = "cloudflare needs a cloudflare_api_token; rfc2136 needs a dns_server and a tsig_secret (not empty)."
    }
  }
}

resource "local_file" "fullchain" {
  count           = var.output_dir == null ? 0 : 1
  filename        = "${var.output_dir}/${var.domain_name}.crt"
  content         = "${acme_certificate.wildcard.certificate_pem}${acme_certificate.wildcard.issuer_pem}"
  file_permission = "0644"

  directory_permission = "0700"
}

resource "local_sensitive_file" "key" {
  count           = var.output_dir == null ? 0 : 1
  filename        = "${var.output_dir}/${var.domain_name}.key"
  content         = acme_certificate.wildcard.private_key_pem
  file_permission = "0600"

  directory_permission = "0700"
}
