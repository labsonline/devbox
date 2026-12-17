# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

variable "name" {
  type    = string
  default = "kind"
}

variable "node_image" {
  description = "kindest/node image, pinned by digest. null uses the provider's default."
  type        = string
  default     = null
}

variable "kubeconfig_path" {
  type = string
}

variable "disable_default_cni" {
  description = "Leave the node NotReady until a CNI (Cilium) is installed."
  type        = bool
  default     = false
}

variable "kube_proxy_mode" {
  description = "\"none\" when Cilium replaces kube-proxy."
  type        = string
  default     = "kube-proxy"
}

variable "enable_audit" {
  description = "API server audit logging, all or nothing: mounts files/policy.yaml, adds audit-log-path and audit-policy-file, and mounts the policy and log volumes."
  type        = bool
  default     = false
}

variable "enable_dnsmasq" {
  description = "Run dnsmasq in the node so dnsmasq_domain and its subdomains resolve to the node's address. Installs the package with apt, so the node needs internet access."
  type        = bool
  default     = false
}

variable "dnsmasq_domain" {
  description = "Domain dnsmasq answers for, with all its subdomains."
  type        = string
  default     = "svc.local"
}

variable "mount_docker_socket" {
  description = "Mount the host's /var/run/docker.sock into the node. Pods that reach it control the host's Docker."
  type        = bool
  default     = false
}

variable "service_node_port_range" {
  description = "kube-apiserver --service-node-port-range, e.g. \"1-32767\". null keeps the default."
  type        = string
  default     = null
}

variable "network_label" {
  description = "Docker label key set on the network this module creates. It tells a module-made network from one to reuse."
  type        = string
}

variable "create_network" {
  description = "null: create the \"kind\" Docker network unless an unmanaged one exists, then reuse it. true or false forces either. A reused network ignores subnet and subnet_v6."
  type        = bool
  default     = null
}

variable "subnet" {
  type    = object({ cidr = string, gateway = string })
  default = { cidr = "10.20.0.0/16", gateway = "10.20.0.1" }
}

variable "subnet_v6" {
  description = "Also switches the cluster to dual-stack."
  type        = object({ cidr = string, gateway = string })
  default     = null
}

variable "port_mappings" {
  description = "Node ports published on the host. Leave empty if Traefik already holds 80/443."
  type        = list(object({ container_port = number, host_port = number }))
  default     = []
}

variable "containerd_config_patches" {
  description = "TOML patches merged into containerd's config, e.g. a registry mirror."
  type        = list(string)
  default     = []
}

variable "extra_mounts" {
  description = "Host paths mounted into the control-plane node. A relative host_path resolves against the directory Terraform runs in, so pass absolute paths."
  type = list(object({
    host_path      = string
    container_path = string
    read_only      = optional(bool, false)
  }))
  default = []
}

variable "kubeadm_config_patches" {
  description = "YAML kubeadm patches for the control-plane node, e.g. API audit flags. Mount what they reference with extra_mounts."
  type        = list(string)
  default     = []
}

variable "node_labels" {
  type    = map(string)
  default = {}
}
