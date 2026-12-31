# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

locals {
  subject  = { country = "CA", province = "ON", locality = "Toronto" }
  external = var.external_root != null
  issuing  = var.issuer_dir != null    # leaves only, under another instance's intermediate
  signing  = var.root_cert_pem != null # intermediate signed here by another instance's root
  has_ca   = !local.external && !local.issuing && !local.signing
  keys     = toset(concat(local.has_ca ? ["root"] : [], local.issuing ? [] : ["intermediate"], keys(var.leaves)))
  ca_uses  = ["cert_signing", "crl_signing"]

  # A signed chain is the intermediate followed by the root.
  chain_pem = local.issuing ? try(file("${var.issuer_dir}/ca-bundle.pem"), "") : try(var.external_root.chain_pem, "")
  external_chain = try([
    for cert in regexall("-----BEGIN CERTIFICATE-----[^-]+-----END CERTIFICATE-----", local.chain_pem) : "${cert}\n"
  ], [])

  # Whether the RSA chain has a signed intermediate to issue from.
  signed = local.has_ca || local.signing || length(local.external_chain) == 2
  issued = { for name, leaf in var.leaves : name => leaf if local.signed }

  intermediate_key_pem  = local.issuing ? sensitive(try(file("${var.issuer_dir}/intermediate-key.pem"), "")) : try(tls_private_key.this["intermediate"].private_key_pem, null)
  intermediate_cert_pem = local.has_ca || local.signing ? one(tls_locally_signed_cert.intermediate[*].cert_pem) : try(local.external_chain[0], null)
  root_cert_pem         = local.has_ca ? one(tls_self_signed_cert.root[*].cert_pem) : local.signing ? var.root_cert_pem : try(local.external_chain[1], null)
  ca_bundle             = local.signed ? join("", [local.intermediate_cert_pem, local.root_cert_pem]) : null

  # Only a module with its own root can sign requests.
  signable_csrs = { for name, csr in var.csrs : name => csr if local.has_ca }
  csr_chains = {
    for name, c in tls_locally_signed_cert.csr : name => "${c.cert_pem}${local.root_cert_pem}"
  }

  mldsa_chain = try(trimspace(var.external_root.mldsa_chain_pem), "")
  mldsa_ready = !local.external || local.mldsa_chain != ""
}
