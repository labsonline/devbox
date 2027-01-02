# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

variable "distribution" {
  description = "Cluster engine: \"kind\", \"k0s\" or \"apple\" (Apple's `container cluster`, macOS only). Variables for the other engines are ignored."
  nullable    = false
  type        = string
  default     = "kind"

  validation {
    condition     = contains(["kind", "k0s", "apple"], var.distribution)
    error_message = "distribution must be \"kind\", \"k0s\" or \"apple\"."
  }
}

variable "name" {
  description = "Cluster name. The control-plane container is <name>-control-plane (kind) or <name> (apple)."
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

variable "enable_admission" {
  description = "k0s only, Kubernetes 1.36 or later: PodSecurity and ValidatingAdmissionPolicy. Uploads config.yaml and protect.yaml (static manifests, read by kube-apiserver) and vap.yaml (applied by k0s from /var/lib/k0s/manifests/admission) to the controllers. Once protect.yaml is active, changing or removing vap.yaml is blocked at the API, so k0s cannot update or prune it; set admission_gitops_user to the identity that applies it, or remove protect.yaml first."
  nullable    = false
  type        = bool
  default     = false
}

variable "enable_dnsmasq" {
  description = "Run dnsmasq on the node (kind) or on each controller host (k0s, in the k0sctl apply.before hook) so dnsmasq_domain and its subdomains resolve to its address. Installs the package with apt, so it needs internet access. On k0s, a host resolves the domain itself only with systemd-resolved. Turning this off does not remove an installed dnsmasq."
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

variable "dnsmasq_upstream" {
  description = "IPv4 DNS server dnsmasq forwards to (kind and k0s). null picks the one the node learned on its interface, which is wrong when DHCP hands out a resolver that does not answer."
  type        = string
  default     = null

  validation {
    condition = var.dnsmasq_upstream == null || (
      can(regex("^([0-9]{1,3}\\.){3}[0-9]{1,3}$", coalesce(var.dnsmasq_upstream, ""))) &&
      try(alltrue([for o in split(".", coalesce(var.dnsmasq_upstream, "0.0.0.0")) : tonumber(o) <= 255]), false)
    )
    error_message = "dnsmasq_upstream must be an IPv4 address."
  }
}

variable "dnsmasq_interface" {
  description = "k0s only: network interface whose IPv4 address dnsmasq answers with."
  nullable    = false
  type        = string
  default     = "eth0"

  validation {
    condition     = can(regex("^[A-Za-z0-9][A-Za-z0-9._-]{0,14}$", var.dnsmasq_interface))
    error_message = "dnsmasq_interface must be an interface name (letters, digits, dots, underscores and hyphens, up to 15 characters)."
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

variable "admission_extra_namespaces" {
  description = "k0s only, with enable_admission: namespaces added to kube-system. They are exempt from PodSecurity (config.yaml), from the host-access rule (vap.yaml infraNS) and may be created with a weaker PSA level (protect.yaml). Anyone who can create pods there skips the host-access rule, so limit it with RBAC."
  nullable    = false
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for n in var.admission_extra_namespaces : can(regex("^[a-z0-9]([-a-z0-9]*[a-z0-9])?$", n)) && length(n) <= 63])
    error_message = "Namespaces must be valid DNS labels (at most 63 characters)."
  }
}

variable "admission_label_prefix" {
  description = "k0s only, with enable_admission: prefix of the <prefix>/protected label that vap.yaml puts on its objects and protect.yaml locks. Must be a DNS subdomain. null uses network_label."
  type        = string
  default     = null

  validation {
    condition     = var.admission_label_prefix == null ? true : can(regex("^([a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?)(\\.[a-z0-9]([-a-z0-9]{0,61}[a-z0-9])?)*$", var.admission_label_prefix)) && length(var.admission_label_prefix) <= 253
    error_message = "admission_label_prefix must be a DNS subdomain such as example.com (labels up to 63 characters, 253 in total)."
  }
}

variable "admission_breakglass_group" {
  description = "k0s only, with enable_admission: group that skips the deny-node-access-pods policy in vap.yaml. null (default) leaves the policy unconditional. Anyone with system:masters can impersonate the group, so use a dedicated one."
  type        = string
  default     = null

  validation {
    condition     = var.admission_breakglass_group == null || can(regex("^[A-Za-z0-9:@._/+=,-]+$", coalesce(var.admission_breakglass_group, "")))
    error_message = "admission_breakglass_group may only contain letters, digits and : @ . _ / + = , - (it is rendered into YAML and CEL)."
  }
}

variable "admission_gitops_user" {
  description = "k0s only, with enable_admission: user allowed to change the protected admission objects that protect.yaml locks (not namespaces or their PSA labels), e.g. system:serviceaccount:projectsveltos:sveltos-applier. null (default) locks everyone out. Anyone with system:masters can impersonate it."
  type        = string
  default     = null

  validation {
    condition     = var.admission_gitops_user == null || can(regex("^[A-Za-z0-9:@._/+=,-]+$", coalesce(var.admission_gitops_user, "")))
    error_message = "admission_gitops_user may only contain letters, digits and : @ . _ / + = , - (it is rendered into YAML and CEL)."
  }
}

variable "output_dir" {
  description = "k0s only: directory for the rendered cluster.yaml. It holds SSH key paths, so keep it out of git. null uses .k0sctl/ in the root module."
  type        = string
  default     = null

  validation {
    condition     = var.output_dir == null ? true : trimspace(var.output_dir) != ""
    error_message = "output_dir must be a directory path, or null for the default."
  }
}

variable "k0s" {
  description = <<-EOT
    Used only when distribution = "k0s". Needs k0sctl on PATH and SSH access with passwordless sudo on every host.
    - hosts[].address is the SSH address, also the default external address of a single controller. private_address, when set, is what the cluster itself uses: the API and etcd address, node IPs and Cilium.
    - hosts[].bastion: a jump host that SSH to the host goes through. Its key defaults to the host's.
    - only_bind_to_address: bind the API server to the controller's address only. With one controller whose private_address differs from address, external_address is then required.
    - network_provider: "custom" installs Cilium from a Helm chart; any other value (e.g. "calico") is passed to k0s and no Cilium is installed.
    - kube_proxy_disabled: also sets Cilium's kubeProxyReplacement, and can only be true with network_provider "custom". Defaults to true with network_provider "custom", where Cilium replaces kube-proxy, and to false with any other provider.
    - vrrp: k0s control plane load balancing with keepalived (multicast VRRP; needs vrrp_auth_pass and at least two controllers). Required with more than one controller. Cilium talks to the first virtual IP.
    - external_address: the name or address clients use for the API, written to externalAddress and the certificate SANs, e.g. a DNS name for the VIP. Defaults to the first virtual IP, or the controller's address with one controller.
    - dual_stack: enables IPv6 (needs address_v6 on every controller). Also sets etcd's peerAddress, the pod and service CIDRs and Cilium's nodePort addresses.
  EOT
  type = object({
    version          = string
    external_address = optional(string)
    vrrp = optional(object({
      virtual_ips       = list(string) # CIDRs, e.g. 172.16.0.100/16
      virtual_router_id = optional(number)
      interface         = optional(string)
    }))
    ssh_key_path = optional(string)
    hosts = list(object({
      address    = string
      address_v6 = optional(string)
      role       = string # controller | controller+worker | worker
      user       = optional(string, "ubuntu")
      ssh_port   = optional(number, 22)
      key_path   = optional(string)
      bastion = optional(object({
        address  = string
        user     = optional(string, "ubuntu")
        ssh_port = optional(number, 22)
        key_path = optional(string)
      }))
      private_address = optional(string)
      install_flags   = optional(list(string), [])
      no_taints       = optional(bool, false)
    }))
    only_bind_to_address = optional(bool, false)
    network_provider     = optional(string, "custom")
    kube_proxy_disabled  = optional(bool)
    feature_gates = optional(list(object({
      name       = string
      enabled    = optional(bool, true)
      components = optional(list(string))
    })), [])
    dual_stack = optional(object({
      pod_cidr        = optional(string, "10.244.0.0/16")
      service_cidr    = optional(string, "10.96.0.0/12")
      pod_cidr_v6     = optional(string, "fd00:10:244::0/112")
      service_cidr_v6 = optional(string, "fd00:10:96::0/108")
    }))
  })
  default = null

  validation {
    condition = var.k0s == null ? true : alltrue([
      for h in var.k0s.hosts : contains(["controller", "controller+worker", "worker"], h.role)
    ])
    error_message = "Every k0s host role must be controller, controller+worker or worker."
  }

  validation {
    condition     = var.k0s == null ? true : length(var.k0s.network_provider) > 0
    error_message = "k0s.network_provider must not be empty."
  }
}

variable "apple" {
  description = <<-EOT
    Used only when distribution = "apple". Needs Apple's `container` CLI (1.7 or later) on PATH. node_image (null keeps the CLI's kindest/node default),
    disable_default_cni (installs no CNI), kubeconfig_path, node_labels, enable_audit, enable_dnsmasq and service_node_port_range apply to it;
    the other kind settings (mounts, kubeadm and containerd patches, port mappings, subnets, Docker socket, admission) are ignored.
    - cpus, memory: size of the control-plane node, or of the single node (null: the CLI's default, a quarter of the host).
    - workers: worker groups; count defaults to 1, and cpus and memory left out take the CLI's default.
    - shared_image_store: let nodes pull images built with `container build`.
    - scheme, max_concurrent_downloads: registry scheme and download concurrency.
  EOT
  type = object({
    cpus   = optional(number)
    memory = optional(string)
    workers = optional(list(object({
      count  = optional(number, 1)
      cpus   = optional(number)
      memory = optional(string)
    })), [])
    shared_image_store       = optional(bool, false)
    scheme                   = optional(string)
    max_concurrent_downloads = optional(number)
  })
  default = null

  validation {
    condition     = var.apple == null ? true : (var.apple.scheme == null ? true : contains(["http", "https"], var.apple.scheme))
    error_message = "apple.scheme must be \"http\" or \"https\"."
  }
}

variable "vrrp_auth_pass" {
  description = "VRRP password for k0s.vrrp, 1 to 8 characters. It only prevents accidental clashes between clusters; it is not a security feature. It lands in the Terraform state and the rendered cluster.yaml."
  type        = string
  sensitive   = true
  default     = null

  validation {
    condition     = var.vrrp_auth_pass == null ? true : length(var.vrrp_auth_pass) >= 1 && length(var.vrrp_auth_pass) <= 8
    error_message = "vrrp_auth_pass must be 1 to 8 characters."
  }
}

variable "enable_bgp" {
  description = "k0s only, needs network_provider = \"custom\": Cilium BGP control plane peering with bgp.peer_ipv4 (and peer_ipv6 when dual stack), an IP pool, and the advertise=bgp node label. Needs k0sctl 0.34.0 or later."
  nullable    = false
  type        = bool
  default     = false
}

variable "bgp" {
  description = "Cilium BGP settings, used when enable_bgp is true. peer_ipv4 is required. pool_blocks entries that are IPv6 are used only when dual stack. local_asn is the cluster's ASN and peer_asn is FRR's: they default to the numbers that service/frr takes the other way round."
  nullable    = false
  type = object({
    local_asn   = optional(number, 64513)
    peer_asn    = optional(number, 64512)
    peer_ipv4   = optional(string)
    peer_ipv6   = optional(string)
    pool_blocks = optional(list(string), ["172.30.255.0/24", "fd00:ff::0/64"])
  })
  default = {}
}

variable "bgp_password_b64" {
  description = "Base64 BGP session password. When set, a bgp-cred Secret is written to the controller's k0s manifests and referenced by Cilium. It also lands in the Terraform state and the rendered cluster.yaml."
  type        = string
  sensitive   = true
  default     = null
}

variable "enable_openebs" {
  description = "k0s only: install the OpenEBS chart. Hostpath volumes by default; openebs_lvm and openebs_zfs switch to those engines instead."
  nullable    = false
  type        = bool
  default     = true
}

variable "openebs_lvm" {
  description = "Use OpenEBS LVM local PV (volume group openebs-vg) and turn hostpath off."
  nullable    = false
  type        = bool
  default     = false
}

variable "openebs_zfs" {
  description = "Use OpenEBS ZFS local PV and turn hostpath off."
  nullable    = false
  type        = bool
  default     = false
}

variable "enable_envoy" {
  description = "k0s only: install the Gateway API and Envoy Gateway chart. With service_node_port_range set, it also adds an EnvoyProxy that publishes node ports 80 and 443."
  nullable    = false
  type        = bool
  default     = true
}

variable "cilium_values" {
  description = "Values of the Cilium umbrella chart (Cilium settings go under a cilium key), merged over the generated values. Below chart key and section, each key you set replaces the generated value."
  type        = any
  default     = {}
  nullable    = false
}

variable "openebs_values" {
  description = "Values of the storage umbrella chart (OpenEBS settings go under an openebs key). Merge rules as cilium_values."
  type        = any
  default     = {}
  nullable    = false
}

variable "envoy_values" {
  description = "Values of the Gateway API umbrella chart (Envoy settings go under envoy, CRD switches under crds). Merge rules as cilium_values."
  type        = any
  default     = {}
  nullable    = false
}
