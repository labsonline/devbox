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
  min_days_remaining        = 30
  recursive_nameservers     = var.recursive_nameservers

  dns_challenge {
    provider = var.dns_provider
    config   = local.dns_config[var.dns_provider]
  }

  lifecycle {
    precondition {
      condition     = (var.dns_provider == "cloudflare" ? var.cloudflare_api_token != null : var.dns_server != null && var.tsig_secret != null)
      error_message = "cloudflare needs cloudflare_api_token; rfc2136 needs dns_server and tsig_secret"
    }
  }
}

resource "local_file" "fullchain" {
  count           = var.output_dir == null ? 0 : 1
  filename        = "${var.output_dir}/${var.domain_name}.crt"
  content         = "${acme_certificate.wildcard.certificate_pem}${acme_certificate.wildcard.issuer_pem}"
  file_permission = "0644"
}

resource "local_sensitive_file" "key" {
  count           = var.output_dir == null ? 0 : 1
  filename        = "${var.output_dir}/${var.domain_name}.key"
  content         = acme_certificate.wildcard.private_key_pem
  file_permission = "0600"
}
