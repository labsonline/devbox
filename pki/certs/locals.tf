# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

locals {
  subject  = { country = "CA", province = "ON", locality = "Toronto" }
  external = var.external_root != null
  keys     = toset(concat(local.external ? [] : ["root"], ["intermediate"], keys(var.leaves)))
  ca_uses  = ["cert_signing", "crl_signing"]

  # A signed chain is the intermediate followed by the root.
  external_chain = try([
    for cert in regexall("-----BEGIN CERTIFICATE-----[^-]+-----END CERTIFICATE-----", var.external_root.chain_pem) : "${cert}\n"
  ], [])

  # Whether the RSA chain has a signed intermediate to issue from.
  signed = !local.external || length(local.external_chain) == 2
  issued = { for name, leaf in var.leaves : name => leaf if local.signed }

  intermediate_cert_pem = local.external ? try(local.external_chain[0], null) : one(tls_locally_signed_cert.intermediate[*].cert_pem)
  root_cert_pem         = local.external ? try(local.external_chain[1], null) : one(tls_self_signed_cert.root[*].cert_pem)
  ca_bundle             = local.signed ? join("", [local.intermediate_cert_pem, local.root_cert_pem]) : null

  # Only a module with its own root can sign requests.
  signable_csrs = { for name, csr in var.csrs : name => csr if !local.external }
  csr_chains = {
    for name, c in tls_locally_signed_cert.csr : name => "${c.cert_pem}${local.root_cert_pem}"
  }

  mldsa_chain = try(trimspace(var.external_root.mldsa_chain_pem), "")
  mldsa_ready = !local.external || local.mldsa_chain != ""
}
