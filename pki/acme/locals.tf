# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

locals {
  dns_config = {
    cloudflare = {
      CF_DNS_API_TOKEN = var.cloudflare_api_token
    }
    rfc2136 = {
      RFC2136_NAMESERVER     = var.dns_server
      RFC2136_TSIG_KEY       = var.tsig_key_name
      RFC2136_TSIG_SECRET    = var.tsig_secret
      RFC2136_TSIG_ALGORITHM = "${var.tsig_algorithm}."
    }
  }
}
