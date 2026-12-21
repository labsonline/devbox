# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

output "unsupported" {
  description = "Settings the chosen container backend ignores, such as restart and no-new-privileges on apple."
  value       = module.bind.unsupported
}
