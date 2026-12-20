# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

output "certificate" {
  value = {
    cert = "${acme_certificate.wildcard.certificate_pem}${acme_certificate.wildcard.issuer_pem}"
    key  = acme_certificate.wildcard.private_key_pem
  }
  sensitive = true
}

output "files" {
  description = "Paths of the certificate and key files written to output_dir, or an empty map."
  value = {
    for f in concat(local_file.fullchain, local_sensitive_file.key) : basename(f.filename) => f.filename
  }
}

output "not_after" {
  value = acme_certificate.wildcard.certificate_not_after
}
