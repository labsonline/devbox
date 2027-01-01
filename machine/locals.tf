# SPDX-License-Identifier: GPL-3.0
# Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

# user-data and network-config are built as HCL objects and yamlencoded instead of
# templated: templatefile() interpolates ${} inside comments and cannot indent PEM
# blocks safely, and optional sections become plain conditionals. A null value drops
# its key, so every optional key is set to null instead of being merged in.

locals {
  is_autoinstall = var.mode == "autoinstall"
  fqdn           = "${var.hostname}.${var.domain}"

  # Autoinstall claims data_disk itself (late-commands); cloud-init does it on first boot.
  claim_disks = !local.is_autoinstall && var.data_disk != null ? [var.data_disk] : []

  packages = distinct(concat(
    var.packages,
    var.install_docker ? ["docker-ce", "docker-ce-cli", "containerd.io"] : [],
    var.extra_packages,
    [for d in local.claim_disks : "lvm2"],
  ))

  docker_apt = {
    sources = {
      docker = {
        source = "deb https://download.docker.com/linux/ubuntu $RELEASE stable"
        keyid  = var.docker_apt_key_id
      }
    }
  }

  # MARK: - network

  devices = var.network_devices

  # Default routes from gateway4 and gateway6, then explicit routes.
  routes = { for name, d in local.devices : name => concat(
    [for g in [d.gateway4, d.gateway6] : { to = "default", via = g } if g != null],
    [for r in d.routes : { for k, v in {
      to        = r.to
      via       = r.via
      metric    = r.metric
      "on-link" = r.on_link
    } : k => v if v != null }],
  ) }

  # Attributes shared by every device type.
  device_common = { for name, d in local.devices : name => { for k, v in {
    dhcp4       = d.dhcp4
    dhcp6       = d.dhcp6
    "accept-ra" = d.accept_ra
    optional    = d.optional
    mtu         = d.mtu
    addresses   = length(d.addresses) > 0 ? d.addresses : null
    routes      = length(local.routes[name]) > 0 ? local.routes[name] : null
    nameservers = length(d.nameservers) == 0 && length(d.search) == 0 ? null : { for k2, v2 in {
      addresses = length(d.nameservers) > 0 ? d.nameservers : null
      search    = length(d.search) > 0 ? d.search : null
    } : k2 => v2 if v2 != null }
  } : k => v if v != null } }

  bond_parameters = { for name, d in local.devices : name => { for k, v in {
    mode                   = coalesce(try(d.bond.mode, null), "active-backup")
    "lacp-rate"            = try(d.bond.lacp_rate, null)
    "mii-monitor-interval" = try(d.bond.mii_monitor_interval, null)
    "transmit-hash-policy" = try(d.bond.transmit_hash_policy, null)
    primary                = try(d.bond.primary, null)
  } : k => v if v != null } if d.type == "bond" }

  bridge_parameters = { for name, d in local.devices : name => { for k, v in {
    stp             = try(d.bridge.stp, null)
    "forward-delay" = try(d.bridge.forward_delay, null)
  } : k => v if v != null } if d.type == "bridge" }

  ethernets = { for name, d in local.devices : name => merge(local.device_common[name], {
    "set-name" = name
    match      = { macaddress = d.mac }
  }) if d.type == "ethernet" }

  bonds = { for name, d in local.devices : name => merge(local.device_common[name], {
    interfaces = d.interfaces
    parameters = local.bond_parameters[name]
  }) if d.type == "bond" }

  bridges = { for name, d in local.devices : name => { for k, v in merge(local.device_common[name], {
    interfaces = d.interfaces
    parameters = length(local.bridge_parameters[name]) > 0 ? local.bridge_parameters[name] : null
  }) : k => v if v != null } if d.type == "bridge" }

  vlans = { for name, d in local.devices : name => merge(local.device_common[name], {
    id   = d.id
    link = d.link
  }) if d.type == "vlan" }

  access_points = { for name, d in local.devices : name => { for ssid, ap in d.access_points : ssid => { for k, v in {
    password = ap.password
    mode     = ap.mode
    bssid    = ap.bssid
    band     = ap.band
    channel  = ap.channel
    hidden   = ap.hidden
    auth = ap.auth == null ? null : { for k2, v2 in {
      "key-management"      = ap.auth.key_management
      method                = ap.auth.method
      identity              = ap.auth.identity
      "anonymous-identity"  = ap.auth.anonymous_identity
      password              = ap.auth.password
      "ca-certificate"      = ap.auth.ca_certificate
      "client-certificate"  = ap.auth.client_certificate
      "client-key"          = ap.auth.client_key
      "client-key-password" = ap.auth.client_key_password
    } : k2 => v2 if v2 != null }
  } : k => v if v != null } } if d.type == "wifi" }

  wifis = { for name, d in local.devices : name => { for k, v in merge(local.device_common[name], {
    "set-name"          = name
    match               = { macaddress = d.mac }
    "regulatory-domain" = d.regulatory_domain
    "access-points"     = local.access_points[name]
  }) : k => v if v != null } if d.type == "wifi" }

  netplan = { for k, v in {
    version   = 2
    ethernets = length(local.ethernets) > 0 ? local.ethernets : null
    wifis     = length(local.wifis) > 0 ? local.wifis : null
    bonds     = length(local.bonds) > 0 ? local.bonds : null
    bridges   = length(local.bridges) > 0 ? local.bridges : null
    vlans     = length(local.vlans) > 0 ? local.vlans : null
  } : k => v if v != null }

  # The NoCloud network-config file is the netplan document without its top-level
  # "network:" key. Raw input is decoded and re-encoded so both sources look alike.
  network_config = (
    var.network_config != null ? yamlencode(try(yamldecode(var.network_config).network, yamldecode(var.network_config))) :
    length(local.devices) > 0 ? yamlencode(local.netplan) :
    null
  )

  # Decided from the inputs, not from network_config: that string is sensitive when
  # a Wi-Fi secret is passed in, and a sensitive value cannot drive count.
  has_network = nonsensitive(var.network_config != null || length(var.network_devices) > 0)

  # Subiquity's autoinstall.network holds a complete netplan document, wrapper included.
  autoinstall_network = local.has_network ? { network = yamldecode(local.network_config) } : null

  # MARK: - network policy

  # Netplan merges files by section and device name, so each entry goes under its device's section.
  # try() leaves an unknown name to the precondition on user_data instead of failing here.
  policy_sections = { ethernet = "ethernets", wifi = "wifis", bond = "bonds", bridge = "bridges", vlan = "vlans" }

  policy_devices = { for name, d in var.network_policy : name => {
    section = try(local.policy_sections[local.devices[name].type], "unknown")
    config = { for k, v in {
      "routing-policy" = length(d.routing_policy) == 0 ? null : [for p in d.routing_policy : { for k2, v2 in {
        from     = p.from
        to       = p.to
        table    = p.table
        priority = p.priority
      } : k2 => v2 if v2 != null }]
      routes = length(d.routes) == 0 ? null : [for r in d.routes : { for k2, v2 in {
        to        = r.to
        via       = r.via
        table     = r.table
        metric    = r.metric
        "on-link" = r.on_link
        scope     = r.scope
      } : k2 => v2 if v2 != null }]
    } : k => v if v != null }
  } }

  has_policy = length(var.network_policy) > 0

  network_policy = local.has_policy ? yamlencode({
    network = merge({ version = 2 }, {
      for section in distinct([for d in values(local.policy_devices) : d.section]) :
      section => { for name, d in local.policy_devices : name => d.config if d.section == section }
    })
  }) : null

  # MARK: - ssh and systemd

  file_header = "# Written by the seed module.\n"

  # ubuntu and rescue are always denied; the variable only adds names.
  ssh_deny_users = distinct(concat(["ubuntu", "rescue"], var.ssh_deny_extra_users))

  ssh_files = concat(
    [{
      path        = "/etc/ssh/sshd_config.d/90-user.conf"
      permissions = "0644"
      owner       = "root"
      content     = "${local.file_header}PasswordAuthentication no\nDenyUsers ${join(" ", local.ssh_deny_users)}\n"
    }],
    var.ssh_ca_public_key == null ? [] : [
      {
        path        = "/etc/ssh/ca.pem"
        permissions = "0644"
        owner       = "root"
        content     = "${trimspace(var.ssh_ca_public_key)}\n"
      },
      {
        path        = "/etc/ssh/sshd_config.d/90-ca.conf"
        permissions = "0644"
        owner       = "root"
        content     = "${local.file_header}TrustedUserCAKeys /etc/ssh/ca.pem\n"
      },
    ],
    # With socket activation the socket is regenerated from these, hence the restart in runcmd.
    var.ssh_listen == null ? [] : [{
      path        = "/etc/ssh/sshd_config.d/10-net.conf"
      permissions = "0644"
      owner       = "root"
      content = join("", concat(
        [local.file_header, "Port ${var.ssh_listen.port}\n", "AddressFamily any\n"],
        [for a in var.ssh_listen.addresses : "ListenAddress ${a}\n"],
      ))
    }],
  )

  media_units = merge(
    var.media_host ? { host = "/media/host" } : {},
    var.media_rosetta ? { rosetta = "/media/rosetta" } : {},
  )
  media_dirs = values(local.media_units)

  # Only the automounts are enabled: the mount units are pulled in on first access.
  enabled_units = concat(
    ["journal-to-tty.service"],
    [for k in keys(local.media_units) : "media-${k}.automount"],
  )

  systemd_unit_names = concat(
    ["journal-to-tty.service"],
    flatten([for k in keys(local.media_units) : ["media-${k}.mount", "media-${k}.automount"]]),
  )

  systemd_files = concat(
    [for n in local.systemd_unit_names : {
      path        = "/etc/systemd/system/${n}"
      permissions = "0644"
      owner       = "root"
      content     = file("${path.module}/files/systemd/${n}")
    }],
    [
      {
        path        = "/etc/systemd/resolved.conf.d/90-seed.conf"
        permissions = "0644"
        owner       = "root"
        content = join("", concat(
          [local.file_header, "[Resolve]\n"],
          length(var.dns_servers) > 0 ? ["DNS=${join(" ", var.dns_servers)}\n"] : [],
          length(var.dns_fallback_servers) > 0 ? ["FallbackDNS=${join(" ", var.dns_fallback_servers)}\n"] : [],
          ["Domains=${join(" ", distinct(concat(["~local", var.domain], var.dns_domains)))}\n"],
        ))
      },
      {
        path        = "/etc/systemd/timesyncd.conf.d/90-seed.conf"
        permissions = "0644"
        owner       = "root"
        content = join("", concat(
          [local.file_header, "[Time]\n"],
          length(var.ntp_servers) > 0 ? ["NTP=${join(" ", var.ntp_servers)}\n"] : [],
          length(var.ntp_pools) > 0 ? ["FallbackNTP=${join(" ", var.ntp_pools)}\n"] : [],
        ))
      },
    ],
    length(var.systemd_manager) == 0 ? [] : [{
      path        = "/etc/systemd/system.conf.d/90-seed.conf"
      permissions = "0644"
      owner       = "root"
      content     = "${local.file_header}[Manager]\n${join("", [for k, v in var.systemd_manager : "${k}=${v}\n"])}"
    }],
  )

  # MARK: - user

  write_files = concat(
    [
      {
        path        = "/usr/lib/systemd/system/user@.service.d/delegate.conf"
        permissions = "0644"
        owner       = "root"
        content     = "[Service]\nDelegate=cpu cpuset io memory pids\n"
      },
      {
        path        = "/etc/environment"
        permissions = "0644"
        owner       = "root"
        content = join("\n", [
          "PATH=\"/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin:/usr/games:/usr/local/games:/snap/bin\"",
          "DOMAIN_NAME=\"${var.domain}\"",
          "EDITOR=\"vim\"",
          "PAGER=\"cat\"",
          "",
        ])
      },
    ],
    # Seed networking applies on first boot; later boots must not re-render it.
    local.has_network ? [{
      path        = "/etc/cloud/cloud.cfg.d/99-disable-network-config.cfg"
      permissions = "0644"
      owner       = "root"
      content     = "network:\n  config: disabled\n"
    }] : [],
    length(var.sysctls) > 0 ? [{
      path        = "/etc/sysctl.d/99-seed.conf"
      permissions = "0644"
      owner       = "root"
      content     = join("", [for k, v in var.sysctls : "${k} = ${v}\n"])
    }] : [],
    # netplan wants its files readable by root only.
    local.has_policy ? [{
      path        = "/etc/netplan/90-policy.yaml"
      permissions = "0600"
      owner       = "root"
      content     = local.network_policy
    }] : [],
    local.systemd_files,
    local.ssh_files,
    [for name, pem in var.ca_certificates : {
      path        = "/usr/local/share/ca-certificates/${name}.crt"
      permissions = "0644"
      owner       = "root"
      content     = pem
    }],
  )

  runcmd = concat(
    # First, so the later commands and phone_home see the final routes.
    local.has_policy ? [["netplan", "apply"]] : [],
    length(var.sysctls) > 0 ? [["sysctl", "--system"]] : [],
    length(var.ca_certificates) > 0 ? [["update-ca-certificates"]] : [],
    length(local.media_dirs) > 0 ? [concat(["mkdir", "-p"], local.media_dirs)] : [],
    [["systemctl", "daemon-reload"]],
    [for u in local.enabled_units : ["systemctl", "enable", "--now", u]],
    length(var.systemd_manager) > 0 ? [["systemctl", "daemon-reexec"]] : [],
    # The drop-ins above always exist, so sshd always restarts to read them.
    [["sh", "-c", "systemctl restart ssh.socket || systemctl restart ssh"]],
    # Runs in cloud-final, after packages, so the docker group exists.
    var.install_docker ? [["usermod", "-aG", "docker", "admin"]] : [],
  )

  admin_user = {
    name  = "admin"
    shell = "/bin/bash"
    # Ubuntu images already have an admin group, so useradd fails unless it is named as
    # the primary group. cloud-init creates a missing one only when groups is not empty.
    primary_group       = "admin"
    groups              = length(var.user_groups) > 0 ? var.user_groups : ["admin"]
    sudo                = "ALL=(ALL) NOPASSWD:ALL"
    lock_passwd         = true
    ssh_authorized_keys = var.ssh_authorized_keys
  }

  rescue_user = {
    name          = "rescue"
    shell         = "/bin/bash"
    groups        = var.user_groups
    sudo          = "ALL=(ALL) NOPASSWD:ALL"
    lock_passwd   = false
    hashed_passwd = var.rescue_password_hash
  }

  # Sections shared by both modes.
  common = {
    fqdn             = local.fqdn
    manage_etc_hosts = true
    # Also rewrites cloud-init's own sshd drop-in, which sorts before ours and would win.
    ssh_pwauth      = false
    package_update  = true
    package_upgrade = true
    # timesyncd is configured by the seed's own drop-in (see write_files).
    ntp         = { enabled = false }
    write_files = local.write_files
    phone_home = var.phone_home_url == null ? null : {
      url   = var.phone_home_url
      post  = ["instance_id", "hostname", "fqdn"]
      tries = 30
    }
    runcmd = length(local.runcmd) > 0 ? local.runcmd : null
  }

  cloud_init_doc = { for k, v in merge(local.common, {
    timezone = var.timezone
    keyboard = { layout = var.keyboard_layout }
    growpart = { mode = "auto", ignore_growroot_disabled = false, devices = ["/"] }
    users    = [local.rescue_user, local.admin_user]
    packages = local.packages
    apt      = var.install_docker ? local.docker_apt : null
    write_files = concat(local.write_files, [for d in local.claim_disks : {
      path        = "/usr/local/sbin/claim-data-disk"
      permissions = "0755"
      owner       = "root"
      content     = file("${path.module}/files/claim-data-disk.sh")
    }])
    # Last on purpose: runcmd reports the status of its last command, so a refused disk shows.
    runcmd = concat(local.runcmd, [for d in local.claim_disks : ["/usr/local/sbin/claim-data-disk", d]])
  }) : k => v if v != null }

  autoinstall_doc = {
    autoinstall = { for k, v in {
      version  = 1
      locale   = var.locale
      timezone = var.timezone
      updates  = "all"
      keyboard = { layout = var.keyboard_layout }
      identity = {
        hostname = var.hostname
        username = "rescue"
        password = var.rescue_password_hash
      }
      storage = {
        layout = { for k2, v2 in {
          name              = var.storage_layout
          "reset-partition" = var.reset_partition
          "sizing-policy"   = var.storage_layout == "lvm" ? "all" : null
          match             = { path = var.install_disk }
        } : k2 => v2 if v2 != null }
      }
      network  = local.autoinstall_network
      kernel   = var.kernel_flavor == null ? null : { flavor = var.kernel_flavor }
      drivers  = { install = true }
      oem      = { install = true }
      ssh      = { "install-server" = true, "allow-pw" = false }
      apt      = var.install_docker ? local.docker_apt : null
      packages = local.packages
      # wipefs clears an old signature that would make pvcreate prompt, which a
      # non-interactive install cannot answer. The disk is claimed on purpose. The first command
      # refuses a data_disk that is another name (a by-id link, say) for the install disk.
      # Built in both modes, so it must not read install_disk (null) in cloud-init mode.
      "late-commands" = !local.is_autoinstall || var.data_disk == null ? [] : [
        "test \"$(readlink -f '${var.install_disk}')\" != \"$(readlink -f '${var.data_disk}')\"",
        "wipefs --all --force '${var.data_disk}'",
        "pvcreate --yes '${var.data_disk}'",
        "vgcreate openebs-vg '${var.data_disk}'",
      ]
      "user-data" = { for k2, v2 in merge(local.common, {
        users = [local.admin_user]
      }) : k2 => v2 if v2 != null }
    } : k => v if v != null }
  }

  # Encoded before choosing: the two documents have different object types.
  user_data = "#cloud-config\n${local.is_autoinstall ? yamlencode(local.autoinstall_doc) : yamlencode(local.cloud_init_doc)}"

  # Derived from the content: a changed seed makes cloud-init run again, an unchanged
  # one keeps the id (and the second plan empty). The hash reveals nothing usable.
  instance_id = "i-${nonsensitive(substr(sha256("${local.user_data}${local.has_network ? local.network_config : ""}"), 0, 12))}"

  meta_data = templatefile("${path.module}/files/meta-data.tftpl", {
    instance_id = local.instance_id
    hostname    = var.hostname
  })

  seed_path = var.seed_format == null ? null : "${coalesce(var.seed_dir, "${var.output_dir}/..")}/${var.seed_name}.${var.seed_format}"
}
