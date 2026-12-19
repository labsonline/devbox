# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

output "image_id" {
  description = "What a container should run: the Docker image id, or the image reference on apple."
  value       = var.backend == "docker" ? docker_image.this[0].image_id : var.name

  depends_on = [terraform_data.apple]
}
