# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

# The docker resources moved into the container modules; these adopt existing state in place.

moved {
  from = docker_image.kms[0]
  to   = module.kms_image[0].docker_image.this[0]
}

moved {
  from = docker_image.auth_setup[0]
  to   = module.auth_setup_image[0].docker_image.this[0]
}

moved {
  from = docker_image.auth[0]
  to   = module.auth_image[0].docker_image.this[0]
}

moved {
  from = docker_image.nethsm[0]
  to   = module.nethsm_image[0].docker_image.this[0]
}

moved {
  from = docker_image.nethsm_provisioner[0]
  to   = module.nethsm_provisioner_image[0].docker_image.this[0]
}

moved {
  from = docker_network.this[0]
  to   = module.network[0].docker_network.this[0]
}

moved {
  from = docker_volume.kms["pki"]
  to   = module.kms_volume["pki"].docker_volume.this[0]
}

moved {
  from = docker_volume.kms["state"]
  to   = module.kms_volume["state"].docker_volume.this[0]
}

moved {
  from = docker_volume.kms["db"]
  to   = module.kms_volume["db"].docker_volume.this[0]
}

moved {
  from = docker_volume.kms["tokens"]
  to   = module.kms_volume["tokens"].docker_volume.this[0]
}

moved {
  from = docker_volume.auth[0]
  to   = module.auth_volume[0].docker_volume.this[0]
}

moved {
  from = docker_volume.nethsm[0]
  to   = module.nethsm_volume[0].docker_volume.this[0]
}

moved {
  from = docker_container.auth_setup[0]
  to   = module.auth_setup[0].docker_container.this[0]
}

moved {
  from = docker_container.auth[0]
  to   = module.auth[0].docker_container.this[0]
}

moved {
  from = docker_container.kms[0]
  to   = module.kms[0].docker_container.this[0]
}

moved {
  from = docker_container.nethsm[0]
  to   = module.nethsm[0].docker_container.this[0]
}

moved {
  from = docker_container.nethsm_provisioner[0]
  to   = module.nethsm_provisioner[0].docker_container.this[0]
}
