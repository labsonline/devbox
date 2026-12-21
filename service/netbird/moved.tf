# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

# The docker resources moved into the container modules; these adopt existing state in place.

moved {
  from = docker_image.setup
  to   = module.setup_image.docker_image.this[0]
}

moved {
  from = docker_image.server
  to   = module.server_image.docker_image.this[0]
}

moved {
  from = docker_image.server_hsm[0]
  to   = module.server_hsm_image[0].docker_image.this[0]
}

moved {
  from = docker_image.dashboard
  to   = module.dashboard_image.docker_image.this[0]
}

moved {
  from = docker_network.this[0]
  to   = module.network[0].docker_network.this[0]
}

moved {
  from = docker_volume.data
  to   = module.data_volume.docker_volume.this[0]
}

moved {
  from = docker_container.setup
  to   = module.setup.docker_container.this[0]
}

moved {
  from = docker_container.hsm_init[0]
  to   = module.hsm_init[0].docker_container.this[0]
}

moved {
  from = docker_container.server
  to   = module.server.docker_container.this[0]
}

moved {
  from = docker_container.dashboard
  to   = module.dashboard.docker_container.this[0]
}
