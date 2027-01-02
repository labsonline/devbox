# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

locals {
  is_kind  = var.distribution == "kind"
  is_k0s   = var.distribution == "k0s"
  is_apple = var.distribution == "apple"

  # MARK: - kind

  network_name = "kind"
  # Value of the var.network_label key on a network this module created.
  network_label_value = "managed"

  # A network this module made carries the label, so it stays managed on later runs.
  # Only an unlabelled network is reused; kind attaches to it by name.
  create_network = !local.is_kind ? false : var.create_network != null ? var.create_network : one(data.external.network[*].result).foreign != "true"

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

  # kubeadm v1beta3 (Kubernetes before 1.36) takes extraArgs as a map and v1beta4 as a list. kind
  # applies a patch only to the config of its apiVersion, so both are emitted.
  api_server_by_version = {
    "kubeadm.k8s.io/v1beta3" = { for a in local.api_server_extra_args : a.name => a.value }
    "kubeadm.k8s.io/v1beta4" = local.api_server_extra_args
  }

  # Nothing to set means no patch, and an empty extraVolumes is left out.
  kubeadm_config_patches = concat(
    length(local.api_server_extra_args) == 0 ? [] : [
      for version, extra_args in local.api_server_by_version : join("\n", concat(
        ["apiVersion: ${version}", "kind: ClusterConfiguration"],
        [yamlencode({ apiServer = merge(
          { extraArgs = extra_args },
          { for key, value in { extraVolumes = local.api_server_extra_volumes } : key => value if length(value) > 0 },
        ) })],
      ))
    ],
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

  # MARK: - apple

  apple_driver = abspath("${path.module}/../scripts/container-driver.py")

  # Everything `container cluster create` takes. A change replaces the cluster. No secrets: the spec is stored in state
  # and read again when the cluster is destroyed.
  apple_cluster_spec = {
    name                     = var.name
    kubeconfig               = abspath(var.kubeconfig_path)
    node_image               = var.node_image
    cni_none                 = var.disable_default_cni
    cpus                     = try(var.apple.cpus, null)
    memory                   = try(var.apple.memory, null)
    workers                  = try(var.apple.workers, [])
    shared_image_store       = try(var.apple.shared_image_store, false)
    scheme                   = try(var.apple.scheme, null)
    max_concurrent_downloads = try(var.apple.max_concurrent_downloads, null)
  }

  # The kind network's default, to tell a subnet someone chose from one that was not set.
  default_subnet = { cidr = "10.20.0.0/16", gateway = "10.20.0.1" }

  # Kind settings the apple engine has no use for; the check in main.tf lists the ones that are set.
  apple_ignored = compact([
    length(var.port_mappings) > 0 ? "port_mappings" : "",
    length(var.containerd_config_patches) > 0 ? "containerd_config_patches" : "",
    length(var.extra_mounts) > 0 ? "extra_mounts" : "",
    length(var.kubeadm_config_patches) > 0 ? "kubeadm_config_patches" : "",
    var.mount_docker_socket ? "mount_docker_socket" : "",
    var.enable_admission ? "enable_admission" : "",
    var.subnet_v6 != null ? "subnet_v6" : "",
    var.subnet != local.default_subnet ? "subnet" : "",
    var.create_network != null ? "create_network" : "",
    var.kube_proxy_mode != "iptables" ? "kube_proxy_mode" : "",
    var.api_server_port != 6443 ? "api_server_port" : "",
  ])

  # What the cluster command has no flag for, applied to the running node. A change re-applies it without a new cluster.
  # The file hashes make an edited policy or script count as a change.
  apple_node_spec = {
    name                    = var.name
    kubeconfig              = abspath(var.kubeconfig_path)
    service_node_port_range = var.service_node_port_range
    audit_policy            = var.enable_audit ? abspath("${path.module}/files/policy.yaml") : null
    audit_policy_sha256     = var.enable_audit ? filesha256("${path.module}/files/policy.yaml") : null
    labels                  = var.node_labels
    dnsmasq = var.enable_dnsmasq ? {
      domain        = var.dnsmasq_domain
      upstream      = var.dnsmasq_upstream
      script        = abspath("${path.module}/files/dnsmasq.sh")
      script_sha256 = filesha256("${path.module}/files/dnsmasq.sh")
    } : null
  }

  # MARK: - k0s

  k0s_hosts = var.k0s == null ? [] : var.k0s.hosts
  # konnectivity connects controllers to workers that cannot be reached directly: it is only
  # left out when every host is a controller (+worker), which is what this module supports.
  k0s_has_worker_only = anytrue([for h in local.k0s_hosts : h.role == "worker"])

  # Manifest-based admission control (staticManifestsDir) sits behind this gate until
  # Kubernetes 1.37; it only concerns the API server, and kubelet rejects unknown gates.
  # A caller's components for that gate are replaced below, since it only works on the API server.
  k0s_feature_gates = [
    for g in concat(
      try(var.k0s.feature_gates, []),
      var.enable_admission && !contains([for g in try(var.k0s.feature_gates, []) : g.name], "ManifestBasedAdmissionControlConfig")
      ? [{ name = "ManifestBasedAdmissionControlConfig", enabled = true, components = ["kube-apiserver"] }] : [],
      ) : {
      for k, v in {
        name       = g.name
        enabled    = g.enabled
        components = g.name == "ManifestBasedAdmissionControlConfig" ? tolist(["kube-apiserver"]) : g.components
      } : k => v if v != null
    }
  ]

  # The Pod Security policy version follows the cluster's own minor release, which the API server always supports.
  k0s_pod_security_version = try("v${regex("^v?([0-9]+\\.[0-9]+)", var.k0s.version)[0]}", "latest")

  k0s_controllers = [for h in local.k0s_hosts : h if strcontains(h.role, "controller")]
  k0s_api_address = try(coalesce(local.k0s_controllers[0].private_address, local.k0s_controllers[0].address), "")
  k0s_ha          = length(local.k0s_controllers) > 1

  k0s_vrrp         = try(var.k0s.vrrp, null)
  k0s_vrrp_has_key = nonsensitive(var.vrrp_auth_pass != null)
  k0s_vip          = try(split("/", local.k0s_vrrp.virtual_ips[0])[0], null)

  # Where clients reach the API: the explicit address, else the VIP, else the only controller.
  k0s_external_address = try(coalesce(try(var.k0s.external_address, null), local.k0s_vip, local.k0s_ha ? null : local.k0s_controllers[0].address), null)
  k0s_endpoint_address = coalesce(local.k0s_external_address, local.k0s_api_address, "unknown")

  k0s_cplb = local.k0s_vrrp == null ? null : {
    enabled = true
    type    = "Keepalived"
    keepalived = {
      vrrpInstances = [{
        for k, v in {
          virtualIPs      = local.k0s_vrrp.virtual_ips
          authPass        = var.vrrp_auth_pass
          virtualRouterID = local.k0s_vrrp.virtual_router_id
          interface       = local.k0s_vrrp.interface
        } : k => v if v != null
      }]
    }
  }

  k0s_network_provider = try(var.k0s.network_provider, "custom")
  k0s_kube_proxy_off   = coalesce(try(var.k0s.kube_proxy_disabled, null), local.k0s_network_provider == "custom")
  k0s_dual_stack       = try(var.k0s.dual_stack, null)
  k0s_is_dual          = local.k0s_dual_stack != null
  k0s_api_address_v6   = try(local.k0s_controllers[0].address_v6, null)

  bgp_has_password = nonsensitive(var.bgp_password_b64 != null)
  bgp_secret_name  = "bgp-cred"
  bgp_pool_blocks  = [for c in var.bgp.pool_blocks : c if local.k0s_is_dual || !strcontains(c, ":")]

  k0s_config_path = abspath("${coalesce(var.output_dir, "${path.root}/.k0sctl")}/cluster.yaml")

  k0s_audit_log_dir = "/var/log/kubernetes"

  k0s_api_extra_args = merge(
    { "kubelet-preferred-address-types" = "InternalIP,Hostname,ExternalIP" },
    var.enable_audit ? {
      "audit-log-maxage"    = "30"
      "audit-log-maxbackup" = "10"
      "audit-log-maxsize"   = "100"
      "audit-log-path"      = "${local.k0s_audit_log_dir}/audit.log"
      "audit-policy-file"   = "/var/lib/k0s/policy.yaml"
    } : {},
    var.enable_admission ? {
      "admission-control-config-file" = "/etc/k0s/admission/config.yaml"
    } : {},
    var.service_node_port_range == null ? {} : {
      "service-node-port-range" = var.service_node_port_range
    },
  )

  # Namespaces exempt from PodSecurity and from the host-access rule, and allowed to be created with a weaker PSA level.
  # Label key prefix that marks objects protect.yaml locks. A Kubernetes label prefix must be a DNS subdomain.
  k0s_admission_label_prefix = coalesce(var.admission_label_prefix, var.network_label)

  k0s_admission_namespaces     = distinct(concat(["kube-system"], var.admission_extra_namespaces))
  k0s_admission_namespaces_cel = "[${join(",", [for n in local.k0s_admission_namespaces : "'${n}'"])}]"

  k0s_sans = distinct(compact(concat(
    [local.k0s_external_address],
    [for c in local.k0s_controllers : c.address],
    [for c in local.k0s_controllers : c.private_address],
    local.k0s_is_dual ? [for c in local.k0s_controllers : c.address_v6] : [],
    local.k0s_vrrp == null ? [] : [for v in local.k0s_vrrp.virtual_ips : split("/", v)[0]],
  )))

  # Every entry has the same attributes so the conditionals below unify; nulls are dropped when rendered.
  k0s_files_all = [
    { name = "containerd", dst = "/etc/k0s/containerd.d/systemd.toml", src = abspath("${path.module}/files/systemd.toml"), data = null, perm = "0644" },
  ]

  k0s_files_controller = concat(
    [{
      name = "shared-mounts"
      dst  = "/etc/systemd/system/k0scontroller.service.d/10-shared-mounts.conf"
      src  = null
      perm = "0644"
      data = <<-EOT
        [Service]
        ExecStartPre=/bin/mount --make-rshared /
      EOT
    }],
    var.enable_audit ? [
      {
        name = "audit-log-dir"
        dst  = "/etc/systemd/system/k0scontroller.service.d/20-audit-log-dir.conf"
        src  = null
        perm = "0644"
        # The API server runs as its own user and cannot create its log directory. A reinstall can give that user a
        # new uid, so also re-own files left behind by an earlier install.
        data = <<-EOT
          [Service]
          ExecStartPre=/usr/bin/install -d -o kube-apiserver -g kube-apiserver -m 0750 ${local.k0s_audit_log_dir}
          ExecStartPre=/bin/chown -R kube-apiserver:kube-apiserver ${local.k0s_audit_log_dir}
        EOT
      },
      { name = "audit-policy", dst = "/var/lib/k0s/policy.yaml", src = abspath("${path.module}/files/policy.yaml"), data = null, perm = "0644" },
    ] : [],
    var.enable_bgp && local.bgp_has_password ? [
      {
        name = "bgp-cred"
        dst  = "/var/lib/k0s/manifests/secrets/bgp-cred.yaml"
        src  = null
        perm = "0600"
        # k0s applies manifests from this directory; Cilium reads the password through authSecretRef.
        data = yamlencode({
          apiVersion = "v1"
          kind       = "Secret"
          metadata   = { name = local.bgp_secret_name, namespace = "kube-system" }
          data       = { password = var.bgp_password_b64 }
        })
      },
    ] : [],
    var.enable_admission ? [
      # vap.yaml is a normal object, not a static one (its name lacks the .static.k8s.io suffix), so k0s's manifest
      # deployer creates it from the "admission" stack. protect.yaml must stay a static manifest to be tamper-proof.
      { name = "admission-config", dst = "/etc/k0s/admission/config.yaml", src = null, perm = "0644", data = templatefile("${path.module}/files/config.yaml.tftpl", { namespaces = local.k0s_admission_namespaces, pod_security_version = local.k0s_pod_security_version }) },
      { name = "admission-protect", dst = "/etc/k0s/admission/policies/protect.yaml", src = null, perm = "0644", data = templatefile("${path.module}/files/protect.yaml.tftpl", { namespaces_cel = local.k0s_admission_namespaces_cel, gitops_user = var.admission_gitops_user, label_prefix = local.k0s_admission_label_prefix }) },
      { name = "admission-vap", dst = "/var/lib/k0s/manifests/admission/vap.yaml", src = null, perm = "0644", data = templatefile("${path.module}/files/vap.yaml.tftpl", { namespaces_cel = local.k0s_admission_namespaces_cel, breakglass_group = var.admission_breakglass_group, label_prefix = local.k0s_admission_label_prefix }) },
    ] : [],
  )

  # Uploaded sources that change the cluster when edited, for the apply trigger.
  k0s_source_files = distinct(compact([for f in concat(local.k0s_files_all, local.k0s_files_controller) : f.src]))

  # The script travels inside the hook: files are uploaded after the before-hooks run, so it cannot be uploaded first.
  k0s_dnsmasq_hooks = [
    "command -v dnsmasq >/dev/null || { sudo apt-get update -qq && sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq dnsmasq; }",
    "echo '${filebase64("${path.module}/files/dnsmasq.sh")}' | base64 -d | sudo env DOMAIN_NAME='${var.dnsmasq_domain}' IFACE='${var.dnsmasq_interface}' UPSTREAM_DNS='${var.dnsmasq_upstream == null ? "" : var.dnsmasq_upstream}' bash -s",
  ]

  k0s_hosts_yaml = yamlencode([
    for h in local.k0s_hosts : {
      for key, value in {
        role           = h.role
        noTaints       = h.no_taints ? true : null
        privateAddress = h.private_address
        # k0s applies --labels only when a node registers; k0sctl sets these on every apply, so existing nodes get them.
        labels = var.enable_bgp && h.role != "controller" ? { apply = ["advertise=bgp"] } : null
        ssh = {
          for k, v in {
            address = h.address
            user    = h.user
            port    = h.ssh_port
            keyPath = h.key_path != null ? h.key_path : var.k0s.ssh_key_path
            bastion = h.bastion == null ? null : {
              for k, v in {
                address = h.bastion.address
                user    = h.bastion.user
                port    = h.bastion.ssh_port
                keyPath = try(coalesce(h.bastion.key_path, h.key_path, var.k0s.ssh_key_path), null)
              } : k => v if v != null
            }
          } : k => v if v != null
        }
        installFlags = concat(
          strcontains(h.role, "controller") ? ["--disable-components=${local.k0s_has_worker_only ? "metrics-server" : "metrics-server,konnectivity-server"}"] : [],
          [format("--kubelet-extra-args=\"--cgroup-driver=systemd%s\"",
            local.k0s_is_dual && h.address_v6 != null ? " --node-ip=${coalesce(h.private_address, h.address)},${h.address_v6}" : ""
          )],
          var.enable_bgp ? ["--labels=advertise=bgp"] : [],
          h.install_flags,
        )
        files = [
          for f in concat(local.k0s_files_all, strcontains(h.role, "controller") ? local.k0s_files_controller : []) :
          { for k, v in f : k => v if v != null }
        ]
        hooks = {
          install = {
            # Only a controller has the k0s admin kubeconfig that `k0s kubectl` needs.
            after = var.enable_openebs && strcontains(h.role, "controller") ? [<<-EOT
              for i in $(seq 1 20); do
                sudo k0s kubectl label node "$(hostname)" openebs.io/nodeid="$(hostname)" --overwrite && break
                echo "node not registered yet, retrying ($i/20)..."
                sleep 3
              done
            EOT
            ] : []
          }
          apply = {
            before = concat(
              ["echo \"Preparing $(hostname) ${h.role} node\""],
              var.enable_dnsmasq && strcontains(h.role, "controller") ? local.k0s_dnsmasq_hooks : [],
            )
            after = ["echo \"$(hostname) ${h.role} node ready\""]
          }
        }
      } : key => value if value != null
    }
  ])

  k0s_config = !local.is_k0s ? "" : templatefile("${path.module}/files/cluster.yaml.tftpl", {
    name                 = var.name
    k0s_version          = try(var.k0s.version, "")
    api_address          = local.k0s_api_address
    external_address     = local.k0s_external_address
    ha                   = local.k0s_ha
    cplb_enabled         = local.k0s_cplb != null
    cplb                 = local.k0s_cplb
    sans                 = local.k0s_sans
    api_extra_args       = local.k0s_api_extra_args
    hosts_yaml           = local.k0s_hosts_yaml
    only_bind_to_address = try(var.k0s.only_bind_to_address, false)
    network_provider     = local.k0s_network_provider
    kube_proxy_disabled  = local.k0s_kube_proxy_off
    dual_stack           = local.k0s_dual_stack
    feature_gates        = local.k0s_feature_gates
    charts               = local.k0s_charts
  })

  # Cilium is the CNI whenever k0s is told to use a custom one.
  k0s_use_cilium = local.k0s_network_provider == "custom"

  cilium_bgp_peers = concat(
    [{ name = "frrv4", peerASN = var.bgp.peer_asn, peerAddress = var.bgp.peer_ipv4, peerConfigRef = { name = "bgp-peer-config" } }],
    local.k0s_is_dual && var.bgp.peer_ipv6 != null ? [
      { name = "frrv6", peerASN = var.bgp.peer_asn, peerAddress = var.bgp.peer_ipv6, peerConfigRef = { name = "bgp-peer-config" } },
    ] : [],
  )

  cilium_base = {
    cilium = {
      for k, v in {
        kubeProxyReplacement = local.k0s_kube_proxy_off
        # The VIP (always set with several controllers) or the only controller's address, never a name, so the CNI needs no DNS at start-up.
        k8sServiceHost = try(coalesce(local.k0s_vip, local.k0s_api_address), "")
        k8sServicePort = 6443
        operator       = { for k, v in { replicas = 1, rollOutPods = var.enable_bgp ? true : null } : k => v if v != null }

        # Without this Cilium ignores the BGP resources below. The agents and operator read it at start-up only,
        # so their pods are rolled when the configuration changes.
        bgpControlPlane   = var.enable_bgp ? { enabled = true } : null
        rollOutCiliumPods = var.enable_bgp ? true : null

        ipv6 = local.k0s_is_dual ? { enabled = true } : null
        nodePort = local.k0s_is_dual ? {
          addresses = concat(
            [for h in local.k0s_hosts : "${coalesce(h.private_address, h.address)}/32"],
            [for h in local.k0s_hosts : "${h.address_v6}/128" if h.address_v6 != null],
          )
        } : null

        bgp = var.enable_bgp ? {
          enabled = true
          peer = {
            for pk, pv in {
              authSecretRef = local.bgp_has_password ? local.bgp_secret_name : null
              addressFamilies = [
                for afi in concat(["ipv4"], local.k0s_is_dual ? ["ipv6"] : []) :
                { afi = afi, safi = "unicast", advertisements = { matchLabels = { advertise = "bgp" } } }
              ]
            } : pk => pv if pv != null
          }
          instances = [{
            name      = "frr"
            localASN  = var.bgp.local_asn
            overrides = { enabled = true }
            peers     = local.cilium_bgp_peers
          }]
        } : null
        pool = var.enable_bgp ? {
          enabled = true
          blocks  = [for c in local.bgp_pool_blocks : { cidr = c }]
        } : null
      } : k => v if v != null
    }
  }

  openebs_local = var.openebs_lvm || var.openebs_zfs
  kubelet_dir   = "/var/lib/k0s/kubelet/"

  # Hostpath is the chart default. LVM or ZFS turns it off and enables its own engine.
  openebs_base = {
    openebs = {
      for k, v in {
        "openebs-crds" = local.openebs_local ? { csi = { volumeSnapshots = { enabled = true } } } : null
        "lvm-localpv" = var.openebs_lvm ? {
          crds    = { csi = { volumeSnapshots = { enabled = true } } }
          lvmNode = { kubeletDir = local.kubelet_dir }
          class   = { volgroup = "openebs-vg" }
        } : null
        "zfs-localpv" = var.openebs_zfs ? {
          crds    = { csi = { volumeSnapshots = { enabled = true } } }
          zfsNode = { kubeletDir = local.kubelet_dir }
        } : null
        "localpv-provisioner" = local.openebs_local ? {
          hostpathClass = { enabled = false }
          localpv       = { enabled = false }
        } : null
        engines = local.openebs_local ? {
          local = {
            for ek, ev in {
              lvm = var.openebs_lvm ? { enabled = true } : null
              zfs = var.openebs_zfs ? { enabled = true } : null
            } : ek => ev if ev != null
          }
        } : null
      } : k => v if v != null
    }
  }

  # NodePorts 80 and 443 only work when service_node_port_range covers both 80 and 443, so the proxy is set only then.
  envoy_node_ports = var.service_node_port_range == null ? false : (
    tonumber(split("-", var.service_node_port_range)[0]) <= 80 && tonumber(split("-", var.service_node_port_range)[1]) >= 443
  )

  envoy_base = {
    # Envoy's gateway-helm bundles its own experimental Gateway API CRDs (a Helm crds/ directory that values cannot switch off),
    # and they cannot be installed over the standard channel's. Let Envoy supply every CRD; override with envoy_values.
    crds = { standard = { enabled = false } }
    envoy = {
      for k, v in {
        enabled = true
        proxies = local.envoy_node_ports ? [{
          name                  = "envoy-proxy"
          mergeGateways         = true
          ipFamily              = local.k0s_is_dual ? "DualStack" : "IPv4"
          serviceType           = "NodePort"
          externalTrafficPolicy = "Local"
          patch = {
            type = "JSONMerge"
            value = {
              spec = {
                ports = [
                  { name = "http", nodePort = 80, port = 80, protocol = "TCP", targetPort = 10080 },
                  { name = "https", nodePort = 443, port = 443, protocol = "TCP", targetPort = 10443 },
                ]
              }
            }
          }
          logging = { level = { default = "info" } }
        }] : null
        classes = [{
          for ck, cv in {
            name        = "envoy"
            description = "Default Envoy Gateway class"
            parametersRef = local.envoy_node_ports ? {
              group     = "gateway.envoyproxy.io"
              kind      = "EnvoyProxy"
              name      = "envoy-proxy"
              namespace = "kube-system"
            } : null
          } : ck => cv if cv != null
        }]
      } : k => v if v != null
    }
  }

  helm_base = {
    cilium  = local.cilium_base
    openebs = local.openebs_base
    envoy   = local.envoy_base
  }

  helm_override = {
    cilium  = var.cilium_values
    openebs = var.openebs_values
    envoy   = var.envoy_values
  }

  # Overrides win. Maps merge three levels deep (chart key, section, section's keys); lists and anything deeper are replaced.
  # try() falls through to the override, then the base, whenever a side is missing or not a map.
  helm_values = {
    for chart, base in local.helm_base : chart => {
      for k in setunion(keys(base), keys(local.helm_override[chart])) : k => try(
        {
          for k2 in setunion(keys(base[k]), keys(local.helm_override[chart][k])) : k2 => try(
            merge(base[k][k2], local.helm_override[chart][k][k2]),
            local.helm_override[chart][k][k2],
            base[k][k2],
          )
        },
        local.helm_override[chart][k],
        base[k],
      )
    }
  }

  # OCI charts need no Helm repository in the k0s config. Order only has to be ascending, so disabled charts leave gaps.
  k0s_charts = concat(
    local.k0s_use_cilium ? [{
      name      = "cilium"
      chartname = "oci://ghcr.io/labsonline/charts/cni"
      namespace = "kube-system"
      order     = 1
      version   = "1.1.0"
      values    = yamlencode(local.helm_values.cilium)
    }] : [],
    var.enable_openebs ? [{
      name      = "openebs"
      chartname = "oci://ghcr.io/labsonline/charts/csi"
      namespace = "kube-system"
      order     = 2
      version   = "1.1.1"
      values    = yamlencode(local.helm_values.openebs)
    }] : [],
    var.enable_envoy ? [{
      name      = "envoy"
      chartname = "oci://ghcr.io/labsonline/charts/gwapi"
      namespace = "kube-system"
      order     = 3
      version   = "1.0.8"
      values    = yamlencode(local.helm_values.envoy)
    }] : [],
  )
}
