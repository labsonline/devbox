# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

resource "terraform_data" "mldsa" {
  count = var.mldsa_enabled ? 1 : 0

  # The script only reissues what is missing, changed or within 30 days of
  # expiry, so it is safe to run it again. The month makes a normal apply do
  # that once a month; without it a leaf would expire unnoticed.
  triggers_replace = [
    filesha256("${path.module}/files/mldsa.py"),
    var.name,
    var.leaves,
    var.output_dir,
    local.external,
    var.issuer_dir,
    try(filesha256("${var.issuer_dir}/mldsa/intermediate.pem"), ""),
    local.mldsa_chain,
    var.root_mldsa_dir,
    try(filesha256("${var.root_mldsa_dir}/ca.pem"), ""),
    var.mldsa_csrs,
    formatdate("YYYY-MM", plantimestamp()),
  ]

  provisioner "local-exec" {
    command = "uv run \"$SCRIPT\""
    environment = {
      SCRIPT = "${path.module}/files/mldsa.py"
      OUTPUT = "${var.output_dir}/mldsa"
      NAME   = var.name
      LEAVES = jsonencode(var.leaves)

      EXTERNAL_ROOT = local.external ? "1" : ""
      ISSUER        = local.issuing ? "${var.issuer_dir}/mldsa" : ""
      ROOT_DIR      = local.signing ? var.root_mldsa_dir : ""
      CHAIN         = local.mldsa_chain
      CSRS          = jsonencode(var.mldsa_csrs)
    }
  }
}
