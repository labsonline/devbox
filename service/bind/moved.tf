# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

# The docker resources moved into the container modules; these adopt existing state in place.

moved {
  from = docker_image.bind
  to   = module.bind_image.docker_image.this[0]
}

moved {
  from = docker_image.bind_hsm[0]
  to   = module.bind_hsm_image[0].docker_image.this[0]
}

moved {
  from = docker_image.setup
  to   = module.setup_image.docker_image.this[0]
}

moved {
  from = docker_volume.zones
  to   = module.zones_volume.docker_volume.this[0]
}

moved {
  from = docker_container.setup
  to   = module.setup.docker_container.this[0]
}

moved {
  from = docker_container.bind
  to   = module.bind.docker_container.this[0]
}
