# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

output "ca_bundle" {
  value = local.ca_bundle
}

output "certificates" {
  value = {
    for k, v in var.leaves : k => {
      cert = tls_locally_signed_cert.leaf[k].cert_pem
      key  = tls_private_key.this[k].private_key_pem
    }
  }
  sensitive = true
}

output "files" {
  value = {
    ca    = local_file.ca.filename
    certs = { for k, v in local_file.cert : k => v.filename }
    keys  = { for k, v in local_sensitive_file.key : k => v.filename }
  }
}
