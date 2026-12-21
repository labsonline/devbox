# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

variable "name" {
  description = "Cluster name. The control-plane container is <name>-control-plane."
  nullable    = false
  type        = string
  default     = "kind"

  validation {
    condition     = can(regex("^[a-z0-9]([a-z0-9.-]{0,48}[a-z0-9])?$", var.name))
    error_message = "name must be lower case letters, digits, dots and hyphens, start and end with a letter or digit, up to 50 characters."
  }
}

variable "node_image" {
  description = "kindest/node image, pinned by digest. null uses the provider's default."
  type        = string
  default     = null
}

variable "kubeconfig_path" {
  description = "Where kind writes the cluster's kubeconfig. It holds admin credentials: keep it out of git."
  nullable    = false
  type        = string

  validation {
    condition     = length(var.kubeconfig_path) > 0
    error_message = "kubeconfig_path must not be empty."
  }
}

variable "disable_default_cni" {
  description = "Leave the node NotReady until a CNI (Cilium) is installed."
  nullable    = false
  type        = bool
  default     = false
}

variable "kube_proxy_mode" {
  description = "kube-proxy mode: iptables (kind's default), ipvs or none when Cilium replaces kube-proxy."
  nullable    = false
  type        = string
  default     = "iptables"

  validation {
    condition     = contains(["iptables", "ipvs", "none"], var.kube_proxy_mode)
    error_message = "kube_proxy_mode must be iptables, ipvs or none."
  }
}

variable "api_server_port" {
  description = "Host port of the Kubernetes API, bound to 127.0.0.1. Two clusters on one host need different ports."
  nullable    = false
  type        = number
  default     = 6443

  validation {
    condition     = var.api_server_port >= 1024 && var.api_server_port <= 65535 && floor(var.api_server_port) == var.api_server_port
    error_message = "api_server_port must be a port number from 1024 to 65535."
  }
}

variable "enable_audit" {
  description = "API server audit logging, all or nothing: mounts files/policy.yaml, adds audit-log-path and audit-policy-file, and mounts the policy and log volumes."
  nullable    = false
  type        = bool
  default     = false
}

variable "enable_dnsmasq" {
  description = "Run dnsmasq in the node so dnsmasq_domain and its subdomains resolve to the node's address. Installs the package with apt, so the node needs internet access."
  nullable    = false
  type        = bool
  default     = false
}

variable "dnsmasq_domain" {
  description = "Domain dnsmasq answers for, with all its subdomains."
  nullable    = false
  type        = string
  default     = "svc.local"

  validation {
    condition     = can(regex("^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\\.)*[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$", var.dnsmasq_domain))
    error_message = "dnsmasq_domain must be a lower-case domain name."
  }
}

variable "mount_docker_socket" {
  description = "Mount the host's /var/run/docker.sock into the node. Pods that reach it control the host's Docker."
  nullable    = false
  type        = bool
  default     = false
}

variable "service_node_port_range" {
  description = "kube-apiserver --service-node-port-range, e.g. \"1-32767\". null keeps the default."
  type        = string
  default     = null

  validation {
    # Terraform evaluates both sides of &&, so the arithmetic sits in try for a malformed value.
    condition = var.service_node_port_range == null ? true : (
      can(regex("^[0-9]{1,5}-[0-9]{1,5}$", var.service_node_port_range)) &&
      try(
        tonumber(split("-", var.service_node_port_range)[0]) >= 1 &&
        tonumber(split("-", var.service_node_port_range)[1]) <= 65535 &&
        tonumber(split("-", var.service_node_port_range)[0]) <= tonumber(split("-", var.service_node_port_range)[1]),
        false
      )
    )
    error_message = "service_node_port_range must look like 30000-32767: both ports from 1 to 65535, the first not above the second."
  }
}

variable "network_label" {
  description = "Docker label key set on the network this module creates. It tells a module-made network from one to reuse."
  nullable    = false
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9]([A-Za-z0-9._/-]*[A-Za-z0-9])?$", var.network_label))
    error_message = "network_label must be a label key such as com.example.kind."
  }
}

variable "create_network" {
  description = "null: create the \"kind\" Docker network unless an unmanaged one exists, then reuse it. true or false forces either. A reused network ignores subnet and subnet_v6."
  type        = bool
  default     = null
}

variable "subnet" {
  description = "CIDR and gateway of the network this module creates. The gateway is the host's address on the bridge, which FRR uses as its router id."
  nullable    = false
  type        = object({ cidr = string, gateway = string })
  default     = { cidr = "10.20.0.0/16", gateway = "10.20.0.1" }
}

variable "subnet_v6" {
  description = "Also switches the cluster to dual-stack."
  type        = object({ cidr = string, gateway = string })
  default     = null
}

variable "port_mappings" {
  description = "Node ports published on the host. Leave empty if Traefik already holds 80/443."
  nullable    = false
  type        = list(object({ container_port = number, host_port = number }))
  default     = []
}

variable "containerd_config_patches" {
  description = "TOML patches merged into containerd's config, e.g. a registry mirror."
  nullable    = false
  type        = list(string)
  default     = []
}

variable "extra_mounts" {
  description = "Host paths mounted into the control-plane node. A relative host_path resolves against the directory Terraform runs in, so pass absolute paths."
  nullable    = false
  type = list(object({
    host_path      = string
    container_path = string
    read_only      = optional(bool, false)
  }))
  default = []
}

variable "kubeadm_config_patches" {
  description = "YAML kubeadm patches for the control-plane node, e.g. API audit flags. Mount what they reference with extra_mounts."
  nullable    = false
  type        = list(string)
  default     = []
}

variable "node_labels" {
  description = "Labels set on the control-plane node."
  nullable    = false
  type        = map(string)
  default     = {}
}
