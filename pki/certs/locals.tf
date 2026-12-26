# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

locals {
  subject   = { country = "CA", province = "ON", locality = "Toronto" }
  keys      = toset(concat(["root", "intermediate"], keys(var.leaves)))
  ca_uses   = ["cert_signing", "crl_signing"]
  ca_bundle = "${tls_locally_signed_cert.intermediate.cert_pem}${tls_self_signed_cert.root.cert_pem}"

  csr_chains = {
    for name, c in tls_locally_signed_cert.csr : name => "${c.cert_pem}${tls_self_signed_cert.root.cert_pem}"
  }
}
