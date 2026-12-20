# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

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
  # Without a CNI the nodes stay NotReady until Cilium is installed, so waiting would time out.
  wait_for_ready = !var.disable_default_cni

  kind_config {
    kind        = "Cluster"
    api_version = "kind.x-k8s.io/v1alpha4"

    containerd_config_patches = var.containerd_config_patches

    networking {
      api_server_address  = "127.0.0.1"
      api_server_port     = tostring(var.api_server_port)
      disable_default_cni = var.disable_default_cni
      kube_proxy_mode     = var.kube_proxy_mode
      ip_family           = var.subnet_v6 == null ? "ipv4" : "dual"
    }

    node {
      role                   = "control-plane"
      labels                 = var.node_labels
      kubeadm_config_patches = local.kubeadm_config_patches

      dynamic "extra_mounts" {
        for_each = local.extra_mounts
        content {
          host_path      = extra_mounts.value.host_path
          container_path = extra_mounts.value.container_path
          read_only      = extra_mounts.value.read_only
        }
      }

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

# kind nodes are plain containers, and neither provider can run commands in one, so use the docker CLI.
resource "terraform_data" "dnsmasq" {
  count = var.enable_dnsmasq ? 1 : 0

  # Re-run when the cluster is recreated, the script changes or the domain changes.
  triggers_replace = [
    kind_cluster.this.id,
    filesha256("${path.module}/files/dnsmasq.sh"),
    var.dnsmasq_domain,
  ]

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    environment = {
      NODE        = "${var.name}-control-plane"
      DOMAIN_NAME = var.dnsmasq_domain
      SCRIPT      = "${path.module}/files/dnsmasq.sh"
    }
    command = <<-EOT
      set -Eeuo pipefail
      # Install only when missing, so a re-run does not need the network.
      docker exec "$NODE" bash -c 'command -v dnsmasq >/dev/null || { apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq dnsmasq; }'
      docker cp "$SCRIPT" "$NODE:/usr/local/bin/dnsmasq.sh"
      docker exec -e DOMAIN_NAME="$DOMAIN_NAME" "$NODE" bash /usr/local/bin/dnsmasq.sh
    EOT
  }
}
