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

output "csr_certificates" {
  description = "Signed external CA certificates by csrs name: cert, and chain (cert followed by the root)."
  value = {
    for k, v in tls_locally_signed_cert.csr : k => {
      cert  = v.cert_pem
      chain = local.csr_chains[k]
    }
  }
}

output "files" {
  value = {
    ca         = local_file.ca.filename
    certs      = { for k, v in local_file.cert : k => v.filename }
    keys       = { for k, v in local_sensitive_file.key : k => v.filename }
    csrs       = { for k, v in local_file.csr_cert : k => v.filename }
    csr_chains = { for k, v in local_file.csr_chain : k => v.filename }
  }
}

output "mldsa_files" {
  description = "Paths of the ML-DSA chain and leaves, or null when mldsa_enabled is false."
  value = var.mldsa_enabled ? {
    ca           = "${var.output_dir}/mldsa/ca.pem"
    intermediate = "${var.output_dir}/mldsa/intermediate-full.pem"
    certs        = { for k, v in var.leaves : k => "${var.output_dir}/mldsa/${k}.pem" }
    keys         = { for k, v in var.leaves : k => "${var.output_dir}/mldsa/${k}-key.pem" }
  } : null
  depends_on = [terraform_data.mldsa]
}
