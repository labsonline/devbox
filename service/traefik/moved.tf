# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

# The docker resources moved into the container modules; these adopt existing state in place.

moved {
  from = docker_image.this
  to   = module.image.docker_image.this[0]
}

moved {
  from = docker_container.this
  to   = module.traefik.docker_container.this[0]
}
