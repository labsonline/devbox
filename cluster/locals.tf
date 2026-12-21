# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

locals {
  network_name = "kind"
  # Value of the var.network_label key on a network this module created.
  network_label_value = "managed"

  # A network this module made carries the label, so it stays managed on later runs.
  # Only an unlabelled network is reused; kind attaches to it by name.
  create_network = var.create_network != null ? var.create_network : one(data.external.network[*].result).foreign != "true"

  audit_policy_path = "/etc/kubernetes/policies/audit-policy.yaml"
  audit_policy_dir  = dirname(local.audit_policy_path)
  audit_log_dir     = "/var/log/kubernetes"

  # Paths inside the node container. Audit is on or off as one unit.
  api_server_extra_args = concat(
    var.enable_audit ? [
      { name = "audit-log-path", value = "${local.audit_log_dir}/kube-apiserver-audit.log" },
      { name = "audit-policy-file", value = local.audit_policy_path },
      # Rotate the log: it lives on the node's disk, which is the host's.
      { name = "audit-log-maxage", value = "7" },
      { name = "audit-log-maxbackup", value = "3" },
      { name = "audit-log-maxsize", value = "100" },
    ] : [],
    var.service_node_port_range == null ? [] : [
      { name = "service-node-port-range", value = var.service_node_port_range },
    ],
  )

  api_server_extra_volumes = var.enable_audit ? [
    { name = "audit-policies", hostPath = local.audit_policy_dir, mountPath = local.audit_policy_dir, readOnly = true, pathType = "DirectoryOrCreate" },
    { name = "audit-logs", hostPath = local.audit_log_dir, mountPath = local.audit_log_dir, readOnly = false, pathType = "DirectoryOrCreate" },
  ] : []

  # Keys with nothing to set are dropped, so no patch is emitted when all of it is off.
  api_server = {
    for key, value in {
      extraArgs    = local.api_server_extra_args
      extraVolumes = local.api_server_extra_volumes
    } : key => value if length(value) > 0
  }

  kubeadm_config_patches = concat(
    length(local.api_server) == 0 ? [] : [yamlencode({ kind = "ClusterConfiguration", apiServer = local.api_server })],
    var.kubeadm_config_patches,
  )

  extra_mounts = concat(
    var.mount_docker_socket ? [
      { host_path = "/var/run/docker.sock", container_path = "/var/run/docker.sock", read_only = false },
    ] : [],
    var.enable_audit ? [
      { host_path = abspath("${path.module}/files/policy.yaml"), container_path = local.audit_policy_path, read_only = true },
    ] : [],
    var.extra_mounts,
  )
}
