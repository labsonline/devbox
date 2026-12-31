# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

output "ca_bundle" {
  value = local.ca_bundle

  precondition {
    condition     = !local.issuing || local.signed
    error_message = "issuer_dir holds no signed intermediate (ca-bundle.pem): apply that CA first."
  }

  precondition {
    condition     = !local.issuing || (!local.external && length(var.csrs) == 0 && length(var.mldsa_csrs) == 0)
    error_message = "issuer_dir cannot be combined with external_root, csrs or mldsa_csrs."
  }
}

output "root_cert_pem" {
  value = local.root_cert_pem
}

output "root_key_pem" {
  description = "The root's private key, for an instance that signs its intermediate here (root_key_pem). Null without an own root."
  value       = try(tls_private_key.this["root"].private_key_pem, null)
  sensitive   = true
}

output "certificates" {
  value = {
    for k, v in local.issued : k => {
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
    ca         = one(local_file.ca[*].filename)
    csr        = one(local_file.intermediate_csr[*].filename)
    certs      = { for k, v in local_file.cert : k => v.filename }
    keys       = { for k, v in local_sensitive_file.key : k => v.filename }
    csrs       = { for k, v in local_file.csr_cert : k => v.filename }
    csr_chains = { for k, v in local_file.csr_chain : k => v.filename }
  }
}

output "mldsa_files" {
  description = "Paths of the ML-DSA chain and leaves, or null when mldsa_enabled is false."
  value = var.mldsa_enabled ? {
    ca           = local.mldsa_ready ? "${var.output_dir}/mldsa/ca.pem" : null
    intermediate = local.mldsa_ready ? "${var.output_dir}/mldsa/intermediate-full.pem" : null
    certs        = { for k, v in var.leaves : k => "${var.output_dir}/mldsa/${k}.pem" if local.mldsa_ready }
    keys         = { for k, v in var.leaves : k => "${var.output_dir}/mldsa/${k}-key.pem" if local.mldsa_ready }
    csr          = local.external ? "${var.output_dir}/mldsa/intermediate.csr" : null
    csr_chains   = { for k, v in var.mldsa_csrs : k => "${var.output_dir}/mldsa/${k}-chain.pem" }
  } : null
  depends_on = [terraform_data.mldsa]
}
