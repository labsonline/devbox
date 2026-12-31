# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

resource "tls_private_key" "this" {
  for_each  = local.keys
  algorithm = "RSA"
  rsa_bits  = 4096
}

resource "tls_self_signed_cert" "root" {
  count = local.has_ca ? 1 : 0

  private_key_pem       = tls_private_key.this["root"].private_key_pem
  is_ca_certificate     = true
  set_subject_key_id    = true
  validity_period_hours = 43800
  allowed_uses          = local.ca_uses

  subject {
    common_name         = "${var.name} Root CA"
    organization        = var.name
    organizational_unit = "Certificate Authority"
    country             = local.subject.country
    province            = local.subject.province
    locality            = local.subject.locality
  }
}

resource "tls_cert_request" "this" {
  for_each        = setsubtract(local.keys, ["root"])
  private_key_pem = tls_private_key.this[each.key].private_key_pem
  dns_names       = try(var.leaves[each.key].dns_names, [])
  ip_addresses    = try(var.leaves[each.key].ip_addresses, [])

  subject {
    common_name         = try(var.leaves[each.key].common_name, "${var.name} Intermediate CA")
    organization        = var.name
    organizational_unit = "Certificate Authority"
    country             = local.subject.country
    province            = local.subject.province
    locality            = local.subject.locality
  }
}

resource "tls_locally_signed_cert" "intermediate" {
  count = local.has_ca || local.signing ? 1 : 0

  cert_request_pem      = tls_cert_request.this["intermediate"].cert_request_pem
  ca_private_key_pem    = local.signing ? var.root_key_pem : tls_private_key.this["root"].private_key_pem
  ca_cert_pem           = local.root_cert_pem
  is_ca_certificate     = true
  set_subject_key_id    = true
  validity_period_hours = 17520
  early_renewal_hours   = 8760
  allowed_uses          = local.ca_uses

  lifecycle {
    precondition {
      condition = !local.signing || (
        nonsensitive(var.root_key_pem != null) && !local.external && !local.issuing &&
        (!var.mldsa_enabled || var.root_mldsa_dir != null) && length(var.csrs) == 0 && length(var.mldsa_csrs) == 0
      )
      error_message = "root_cert_pem needs root_key_pem (and root_mldsa_dir with mldsa_enabled), and excludes external_root, issuer_dir, csrs and mldsa_csrs."
    }
  }
}

resource "tls_locally_signed_cert" "leaf" {
  for_each              = local.issued
  cert_request_pem      = tls_cert_request.this[each.key].cert_request_pem
  ca_private_key_pem    = local.intermediate_key_pem
  ca_cert_pem           = local.intermediate_cert_pem
  set_subject_key_id    = true
  validity_period_hours = 8664
  early_renewal_hours   = 720
  allowed_uses          = ["digital_signature", "key_encipherment", "${each.value.usage}_auth"]
}

# External CAs, for example one whose key stays in a KMS. Signed by the root, beside
# the intermediate.
resource "tls_locally_signed_cert" "csr" {
  for_each              = local.signable_csrs
  cert_request_pem      = each.value.csr_pem
  ca_private_key_pem    = tls_private_key.this["root"].private_key_pem
  ca_cert_pem           = tls_self_signed_cert.root[0].cert_pem
  is_ca_certificate     = true
  max_path_length       = each.value.max_path_length
  set_subject_key_id    = true
  validity_period_hours = each.value.validity_period_hours
  early_renewal_hours   = each.value.early_renewal_hours
  allowed_uses          = local.ca_uses
}

resource "local_file" "ca" {
  count = local.signed && !local.issuing ? 1 : 0

  filename        = "${var.output_dir}/ca-bundle.pem"
  content         = local.ca_bundle
  file_permission = "0644"
  # The directory also holds private keys, so create it for the owner only.
  directory_permission = "0700"

  lifecycle {
    precondition {
      condition     = var.mldsa_enabled || length(var.mldsa_csrs) == 0
      error_message = "mldsa_csrs needs mldsa_enabled."
    }
  }
}

# The request the external root signs.
resource "local_file" "intermediate_csr" {
  count = local.external ? 1 : 0

  filename             = "${var.output_dir}/intermediate.csr"
  content              = tls_cert_request.this["intermediate"].cert_request_pem
  file_permission      = "0644"
  directory_permission = "0700"

  lifecycle {
    precondition {
      condition     = length(var.csrs) == 0 && length(var.mldsa_csrs) == 0
      error_message = "A CA with an external_root cannot sign csrs or mldsa_csrs."
    }
  }
}

# Lets another instance issue leaves under this intermediate, through issuer_dir.
resource "local_sensitive_file" "intermediate_key" {
  count = local.external || local.signing ? 1 : 0

  filename             = "${var.output_dir}/intermediate-key.pem"
  content              = tls_private_key.this["intermediate"].private_key_pem
  file_permission      = "0600"
  directory_permission = "0700"
}

resource "local_file" "cert" {
  for_each             = local.issued
  filename             = "${var.output_dir}/${each.key}.pem"
  content              = tls_locally_signed_cert.leaf[each.key].cert_pem
  file_permission      = "0644"
  directory_permission = "0700"
}

resource "local_sensitive_file" "key" {
  for_each             = local.issued
  filename             = "${var.output_dir}/${each.key}-key.pem"
  content              = tls_private_key.this[each.key].private_key_pem
  file_permission      = "0600"
  directory_permission = "0700"
}

resource "local_file" "csr_cert" {
  for_each             = local.signable_csrs
  filename             = "${var.output_dir}/${each.key}.pem"
  content              = tls_locally_signed_cert.csr[each.key].cert_pem
  file_permission      = "0644"
  directory_permission = "0700"

  lifecycle {
    # Checked here, not in the variable: a validation may reference another variable only from Terraform 1.9.
    precondition {
      condition = length(setintersection(
        [lower(each.key), "${lower(each.key)}-chain"],
        [for name in keys(var.leaves) : lower(name)],
      )) == 0
      error_message = "The csrs name ${each.key} collides with a leaf: neither <name> nor <name>-chain may be a leaf name."
    }
  }
}

resource "local_file" "csr_chain" {
  for_each             = local.signable_csrs
  filename             = "${var.output_dir}/${each.key}-chain.pem"
  content              = local.csr_chains[each.key]
  file_permission      = "0644"
  directory_permission = "0700"

  depends_on = [local_file.csr_cert] # its precondition guards this file name too
}

# The root and intermediate became optional.
moved {
  from = tls_self_signed_cert.root
  to   = tls_self_signed_cert.root[0]
}

moved {
  from = tls_locally_signed_cert.intermediate
  to   = tls_locally_signed_cert.intermediate[0]
}

moved {
  from = local_file.ca
  to   = local_file.ca[0]
}
