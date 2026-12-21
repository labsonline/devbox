# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

# MARK: kind

resource "docker_network" "this" {
  count = local.is_kind && local.create_network ? 1 : 0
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

# The network and the cluster gained a count, so an existing kind cluster keeps its state addresses.
moved {
  from = docker_network.this
  to   = docker_network.this[0]
}

moved {
  from = kind_cluster.this
  to   = kind_cluster.this[0]
}

resource "kind_cluster" "this" {
  depends_on = [docker_network.this]

  count           = local.is_kind ? 1 : 0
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
      api_server_port     = var.api_server_port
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
}

# Keep the kubeconfig as private as the k0s one: 0600, regardless of how the kind provider wrote it.
resource "terraform_data" "kind_kubeconfig" {
  count = local.is_kind ? 1 : 0

  triggers_replace = [kind_cluster.this[0].id, var.kubeconfig_path]

  provisioner "local-exec" {
    environment = { KUBECONFIG_PATH = kind_cluster.this[0].kubeconfig_path }
    command     = "chmod 0600 \"$KUBECONFIG_PATH\""
  }
}

# kind nodes are plain containers, and neither provider can run commands in one, so use the docker CLI.
resource "terraform_data" "dnsmasq" {
  count = local.is_kind && var.enable_dnsmasq ? 1 : 0

  # Re-run when the cluster is recreated, the script changes or the domain changes.
  triggers_replace = [
    kind_cluster.this[0].id,
    filesha256("${path.module}/files/dnsmasq.sh"),
    var.dnsmasq_domain,
    var.dnsmasq_upstream,
  ]

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    environment = {
      NODE        = "${var.name}-control-plane"
      DOMAIN_NAME = var.dnsmasq_domain
      UPSTREAM    = var.dnsmasq_upstream == null ? "" : var.dnsmasq_upstream
      SCRIPT      = "${path.module}/files/dnsmasq.sh"
    }
    command = <<-EOT
      set -Eeuo pipefail
      # Install only when missing, so a re-run does not need the network.
      docker exec "$NODE" bash -c 'command -v dnsmasq >/dev/null || { apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq dnsmasq; }'
      docker cp "$SCRIPT" "$NODE:/usr/local/bin/dnsmasq.sh"
      docker exec -e DOMAIN_NAME="$DOMAIN_NAME" -e UPSTREAM_DNS="$UPSTREAM" "$NODE" bash /usr/local/bin/dnsmasq.sh
    EOT
  }
}

# MARK: - k0s

resource "local_file" "k0sctl" {
  count = local.is_k0s ? 1 : 0

  filename             = local.k0s_config_path
  content              = local.k0s_config
  file_permission      = "0600"
  directory_permission = "0700"

  lifecycle {
    precondition {
      condition     = var.k0s != null && length(local.k0s_controllers) >= 1
      error_message = "distribution = \"k0s\" needs var.k0s with at least one controller or controller+worker host."
    }
    precondition {
      condition     = !local.k0s_ha || local.k0s_vrrp != null
      error_message = "More than one controller needs k0s.vrrp, a virtual IP in front of them."
    }
    precondition {
      # With one controller the API then listens on private_address only, but clients default to the SSH address.
      condition     = try(!var.k0s.only_bind_to_address || local.k0s_ha || (var.k0s.external_address != null && var.k0s.external_address != "") || local.k0s_api_address == local.k0s_controllers[0].address, true)
      error_message = "k0s.only_bind_to_address binds the API to the controller's private_address: set k0s.external_address to the address clients reach it on (private_address itself, or what forwards to it)."
    }
    precondition {
      condition     = local.k0s_vrrp == null ? true : (local.k0s_ha && local.k0s_vrrp_has_key && length(local.k0s_vrrp.virtual_ips) >= 1)
      error_message = "k0s.vrrp needs at least two controllers, vrrp_auth_pass and one virtual IP; k0s does not support control plane load balancing on a single node."
    }
    precondition {
      condition     = !var.enable_dnsmasq || length(local.k0s_hosts) == 1
      error_message = "enable_dnsmasq on k0s supports a single host only; with several nodes the domain would resolve differently on each."
    }
    precondition {
      condition     = !var.enable_admission || (can(regex("^([a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?)(\\.[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?)*$", local.k0s_admission_label_prefix)) && length(local.k0s_admission_label_prefix) <= 253)
      error_message = "The admission label prefix (admission_label_prefix, else network_label) must be a DNS subdomain such as example.com."
    }
    precondition {
      condition     = !var.enable_admission || alltrue([for g in try(var.k0s.feature_gates, []) : g.name != "ManifestBasedAdmissionControlConfig" || g.enabled])
      error_message = "enable_admission needs the ManifestBasedAdmissionControlConfig feature gate: remove it from k0s.feature_gates or set enabled = true."
    }
    precondition {
      condition     = !var.enable_admission || try(tonumber(regex("^v?1\\.([0-9]+)", var.k0s.version)[0]) >= 36, true)
      error_message = "enable_admission needs Kubernetes 1.36 or later (k0s.version): static admission manifests do not exist before it."
    }
    precondition {
      condition     = !local.k0s_kube_proxy_off || local.k0s_use_cilium
      error_message = "k0s.kube_proxy_disabled needs network_provider = \"custom\": only Cilium, which this module installs, replaces kube-proxy."
    }
    precondition {
      condition     = !local.k0s_is_dual || alltrue([for c in local.k0s_controllers : c.address_v6 != null])
      error_message = "k0s.dual_stack needs address_v6 on every controller host."
    }
    precondition {
      condition     = !var.enable_bgp || (local.k0s_use_cilium && var.bgp.peer_ipv4 != null && (!local.k0s_is_dual || var.bgp.peer_ipv6 != null))
      error_message = "enable_bgp needs k0s.network_provider = \"custom\" (Cilium) and bgp.peer_ipv4, plus bgp.peer_ipv6 on a dual-stack cluster."
    }
    precondition {
      condition     = data.external.k0sctl[0].result.found == "true"
      error_message = "k0sctl is not on PATH. Install it first (brew install k0sctl)."
    }
  }
}

# Install and upgrade. Re-runs when the rendered config, its path or an uploaded file changes; never resets.
resource "terraform_data" "k0s_apply" {
  count = local.is_k0s ? 1 : 0

  triggers_replace = [
    local.k0s_config_path,
    sha256(local.k0s_config),
    [for f in local.k0s_source_files : filesha256(f)],
  ]

  provisioner "local-exec" {
    environment = { K0SCTL_CONFIG = local_file.k0sctl[0].filename }
    command     = "k0sctl apply --config \"$K0SCTL_CONFIG\""
  }
}

# Owns teardown only. A destroy provisioner can read nothing but `self`, so the config path is stored in `input`.
# It depends on k0s_apply, so on destroy it runs first, while the rendered config still exists.
resource "terraform_data" "k0s_cluster" {
  depends_on = [terraform_data.k0s_apply]

  count = local.is_k0s ? 1 : 0
  input = { config = local_file.k0sctl[0].filename }

  provisioner "local-exec" {
    when        = destroy
    environment = { K0SCTL_CONFIG = self.input.config }
    command     = "k0sctl reset --force --config \"$K0SCTL_CONFIG\""
  }
}

# The kubeconfig goes straight to a 0600 file, so it never enters state.
resource "terraform_data" "k0s_kubeconfig" {
  count = local.is_k0s ? 1 : 0

  triggers_replace = [terraform_data.k0s_apply[0].id, var.kubeconfig_path]

  provisioner "local-exec" {
    interpreter = ["bash", "-c"]
    environment = {
      K0SCTL_CONFIG   = local_file.k0sctl[0].filename
      KUBECONFIG_PATH = var.kubeconfig_path
    }
    # Written to a private temporary file next to the target and renamed once k0sctl succeeded,
    # so a failure leaves any existing kubeconfig untouched and never exposes credentials.
    command = "set -Eeuo pipefail; tmp=$(mktemp \"$KUBECONFIG_PATH.XXXXXX\"); trap 'rm -f \"$tmp\"' EXIT; k0sctl kubeconfig --config \"$K0SCTL_CONFIG\" > \"$tmp\"; chmod 0600 \"$tmp\"; mv -f \"$tmp\" \"$KUBECONFIG_PATH\""
  }
}

# MARK: - apple

# Apple's `container cluster` has no Terraform provider, so the driver wraps the CLI. The cluster is created with the
# module's kubeconfig as KUBECONFIG, so ~/.kube/config is never touched. Destroy reads the spec from `self`.
resource "terraform_data" "apple" {
  count = local.is_apple ? 1 : 0

  triggers_replace = [local.apple_cluster_spec]

  provisioner "local-exec" {
    command     = "${local.apple_driver} up cluster"
    environment = { SPEC = jsonencode(local.apple_cluster_spec) }
  }

  provisioner "local-exec" {
    when        = destroy
    command     = "${abspath(path.module)}/../scripts/container-driver.py down cluster"
    environment = { SPEC = jsonencode(self.triggers_replace[0]) }
  }

  lifecycle {
    precondition {
      condition     = data.external.container_cli[0].result.found == "true"
      error_message = "Apple's container CLI is not on PATH. Install it first (brew install container)."
    }
  }
}

resource "terraform_data" "apple_node" {
  depends_on = [terraform_data.apple]

  count            = local.is_apple ? 1 : 0
  triggers_replace = [terraform_data.apple[0].id, local.apple_node_spec]

  provisioner "local-exec" {
    command     = "${local.apple_driver} up node"
    environment = { SPEC = jsonencode(local.apple_node_spec) }
  }
}

check "apple_ignored_settings" {
  assert {
    condition     = !local.is_apple || length(local.apple_ignored) == 0
    error_message = "These kind settings have no effect on the apple engine: ${join(", ", local.apple_ignored)}."
  }
}
