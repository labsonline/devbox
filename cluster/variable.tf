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

variable "node_labels" {
  type    = map(string)
  default = {}
}
