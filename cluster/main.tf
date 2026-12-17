# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

data "external" "network" {
  program = [
    "bash", "${path.module}/files/network-state.sh",
    local.network_name, var.network_label, local.network_label_value,
  ]
}

data "docker_network" "existing" {
  count = local.create_network ? 0 : 1
  name  = local.network_name
}

resource "docker_network" "this" {
  count = local.create_network ? 1 : 0
  name  = local.network_name
  ipv6  = var.subnet_v6 != null

  labels {
    label = var.network_label
    value = local.network_label_value
  }

  dynamic "ipam_config" {
    for_each = [for s in [var.subnet, var.subnet_v6] : s if s != null]
    content {
      subnet  = ipam_config.value.cidr
      gateway = ipam_config.value.gateway
    }
  }
}

resource "kind_cluster" "this" {
  name            = var.name
  node_image      = var.node_image
  kubeconfig_path = var.kubeconfig_path
  # Nodes stay NotReady until Cilium is installed, so waiting would time out.
  wait_for_ready = false

  kind_config {
    kind        = "Cluster"
    api_version = "kind.x-k8s.io/v1alpha4"

    networking {
      api_server_address  = "127.0.0.1"
      api_server_port     = "6443"
      disable_default_cni = var.disable_default_cni
      kube_proxy_mode     = var.kube_proxy_mode
      ip_family           = var.subnet_v6 == null ? "ipv4" : "dual"
    }

    node {
      role   = "control-plane"
      labels = var.node_labels

      dynamic "extra_port_mappings" {
        for_each = var.port_mappings
        content {
          container_port = extra_port_mappings.value.container_port
          host_port      = extra_port_mappings.value.host_port
        }
      }
    }
  }

  depends_on = [docker_network.this]
}
