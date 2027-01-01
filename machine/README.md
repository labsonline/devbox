# machine

**Module:** `machine`
**Source:** `git::https://github.com/labsonline/devbox.git//machine?ref=main`
**Requires:** Terraform >= 1.6; `local` ~> 2.5

## Description

Renders the install seed for an Ubuntu host: `user-data`, `meta-data` and, when you describe the network, `network-config`, plus an optional `seed.iso` or floppy image `seed.img` (the name is set by `seed_name`) with the volume label `cidata`. In `autoinstall` mode the output is a Subiquity autoinstall file for a bare-metal or installer-ISO install, with disk layout and reset partition. In `cloud-init` mode it is plain cloud-config for a cloud image. Both modes take an optional second data disk.

The seed also hardens and prepares the host. It creates an admin user with your SSH keys, locks the `ubuntu` and `rescue` accounts out of SSH, installs your CA certificates, writes sysctls, DNS, NTP and `systemd` manager settings, and can install Docker, trust an SSH user CA and send a phone-home when the first boot finishes. Pair it with [`machine/redfish`](redfish/README.md) to boot a host from the seed.

## Usage

```hcl
module "machine" {
  source = "git::https://github.com/labsonline/devbox.git//machine?ref=main"

  mode                 = "autoinstall"
  output_dir           = "${path.root}/../cidata"
  hostname             = "node-01"
  domain               = "example.com"
  rescue_password_hash = var.rescue_password_hash
  ssh_authorized_keys  = [file(pathexpand("~/.ssh/id_ed25519.pub"))]
  install_disk         = "/dev/vda"
  phone_home_url       = "${var.home_url}/node-01"
  seed_format          = "iso"
}
```

A host with bonded NICs and a VLAN:

```hcl
network_devices = {
  eth0  = { type = "ethernet", mac = "00:00:00:00:CA:FE" }
  eth1  = { type = "ethernet", mac = "00:00:DE:AD:BE:EF" }
  bond0 = { type = "bond", interfaces = ["eth0", "eth1"], bond = { mode = "802.3ad" } }
  oam = {
    type      = "vlan"
    id        = 10
    link      = "bond0"
    addresses = ["10.0.10.2/24"]
    gateway4  = "10.0.10.1"
  }
}
```

Routing tables and routing policies go in `network_policy`, keyed by a device in `network_devices`. They are written to `/etc/netplan/90-policy.yaml` and applied on the first boot, so the installer does not use them:

```hcl
network_policy = {
  oam = {
    routing_policy = [{ from = "10.0.10.2", table = 10, priority = 100 }]
    routes = [
      { to = "0.0.0.0/0", via = "10.0.10.1", table = 10 },
      { to = "10.0.10.0/24", scope = "link", table = 10 },
    ]
  }
}
```

## Inputs

| Name                   | Type           | Default        | Required | Description                                                                                                                                                           |
| ---------------------- | -------------- | -------------- | -------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `mode`                 | `string`       | `"cloud-init"` | No       | "autoinstall" renders Subiquity autoinstall user-data (bare metal or installer ISO). "cloud-init" renders plain cloud-config for a cloud image.                       |
| `output_dir`           | `string`       | -              | Yes      | Directory that receives user-data, meta-data and network-config. Created if missing; the built seed goes to seed_dir.                                                 |
| `seed_dir`             | `string`       | `null`         | No       | Directory that receives the built seed. null puts it in the parent of output_dir, so serving output_dir does not publish the seed.                                    |
| `seed_name`            | `string`       | `"seed"`       | No       | File name of the built seed without its extension, which follows seed_format.                                                                                         |
| `hostname`             | `string`       | -              | Yes      | Host name. The FQDN is `<hostname>.<domain>`.                                                                                                                         |
| `domain`               | `string`       | -              | Yes      | Domain for the FQDN and the DOMAIN_NAME entry in /etc/environment.                                                                                                    |
| `rescue_password_hash` | `string`       | -              | Yes      | sha512crypt hash (openssl passwd -6) for the rescue user. Never a plain password. Sensitive.                                                                          |
| `ssh_authorized_keys`  | `list(string)` | -              | Yes      | Public keys for the admin user, one per entry: type, key and an optional comment, without authorized_keys options.                                                    |
| `user_groups`          | `list(string)` | see code       | No       | Supplementary groups of the admin user.                                                                                                                               |
| `install_disk`         | `string`       | `null`         | No       | Autoinstall only: target disk, for example /dev/nvme0n1.                                                                                                              |
| `storage_layout`       | `string`       | `"direct"`     | No       | Autoinstall only: "direct" (plain partitions), "lvm" (adds sizing-policy all) or "zfs" (ZFS on root, Subiquity's zfs layout).                                         |
| `reset_partition`      | `string`       | `"8G"`         | No       | Autoinstall only: size of the reset partition.                                                                                                                        |
| `data_disk`            | `string`       | `null`         | No       | A second disk for the openebs-vg volume group. autoinstall wipes it; cloud-init claims it only when blank.                                                            |
| `kernel_flavor`        | `string`       | `null`         | No       | Autoinstall only: for example "hwe". null keeps the default kernel.                                                                                                   |
| `ca_certificates`      | `map(string)`  | `{}`           | No       | Name to PEM. Each is installed as /usr/local/share/ca-certificates/<name>.crt. Empty skips the files and update-ca-certificates.                                      |
| `packages`             | `list(string)` | see code       | No       | Packages installed at first boot.                                                                                                                                     |
| `extra_packages`       | `list(string)` | `[]`           | No       | Packages installed in addition to `packages`.                                                                                                                         |
| `install_docker`       | `bool`         | `false`        | No       | Add Docker's apt repository, install docker-ce, and put admin in the docker group (the Docker provider connects as admin over SSH).                                   |
| `docker_apt_key_id`    | `string`       | see code       | No       | Fingerprint of Docker's apt signing key.                                                                                                                              |
| `sysctls`              | `map(string)`  | `{}`           | No       | Written to /etc/sysctl.d/99-seed.conf. Empty skips the file.                                                                                                          |
| `network_devices`      | `map(object)`  | `{}`           | No       | Netplan devices keyed by device name, rendered to network-config (and to autoinstall.network in autoinstall mode).                                                    |
| `network_config`       | `string`       | `null`         | No       | Raw netplan v2 YAML, for anything network_devices cannot express (tunnels, dummy devices, match rules). Overrides network_devices; set only one.                      |
| `network_policy`       | `map(object)`  | `{}`           | No       | Routing tables and policies by device name, written to `/etc/netplan/90-policy.yaml`. Requires those devices in `network_devices`.                                     |
| `phone_home_url`       | `string`       | `null`         | No       | URL the installed system POSTs to on its first boot (cloud-init phone_home: instance_id, hostname and fqdn).                                                          |
| `ntp_pools`            | `list(string)` | see code       | No       | FallbackNTP of systemd-timesyncd, used when ntp_servers is empty or unreachable.                                                                                      |
| `timezone`             | `string`       | `"Etc/UTC"`    | No       | Time zone.                                                                                                                                                            |
| `locale`               | `string`       | `"en_CA"`      | No       | Locale.                                                                                                                                                               |
| `keyboard_layout`      | `string`       | `"us"`         | No       | Keyboard layout.                                                                                                                                                      |
| `seed_format`          | `string`       | `null`         | No       | Also build the seed as one file (volume label cidata) in seed_dir: iso (ISO 9660) or img (1.44 MB FAT12 floppy). null builds nothing.                                 |
| `ssh_deny_extra_users` | `list(string)` | `[]`           | No       | Names added to sshd DenyUsers. ubuntu and rescue are always denied and cannot be removed.                                                                             |
| `ssh_ca_public_key`    | `string`       | `null`         | No       | SSH CA public key (ssh-keygen -f ca): installed as /etc/ssh/ca.pem and trusted for user certificates. null skips it.                                                  |
| `ssh_listen`           | `object`       | `null`         | No       | Opt-in sshd listen configuration (10-net.conf). port defaults to 22; addresses are IPv4 or IPv6, and empty listens on all. null leaves sshd as shipped.               |
| `dns_servers`          | `list(string)` | `[]`           | No       | DNS of systemd-resolved. Empty leaves it unset.                                                                                                                       |
| `dns_fallback_servers` | `list(string)` | see code       | No       | FallbackDNS of systemd-resolved.                                                                                                                                      |
| `dns_domains`          | `list(string)` | `[]`           | No       | Extra Domains of systemd-resolved. ~local and the domain are always set.                                                                                              |
| `ntp_servers`          | `list(string)` | `[]`           | No       | NTP of systemd-timesyncd. Empty leaves it unset, so ntp_pools apply.                                                                                                  |
| `systemd_manager`      | `map(string)`  | see code       | No       | [Manager] settings written to /etc/systemd/system.conf.d/90-seed.conf. Empty skips the file.                                                                          |
| `media_host`           | `bool`         | `false`        | No       | Opt in: mount the hypervisor's host share (9p, tag hostshare) on /media/host through an automount.                                                                    |
| `media_rosetta`        | `bool`         | `false`        | No       | Opt in: mount Rosetta (virtiofs, tag rosetta) on /media/rosetta through an automount.                                                                                 |

## Outputs

| Name                  | Description                                                                                                                                            |
| --------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `user_data_path`      | Path of the written `user-data` (mode 0600).                                                                                                           |
| `meta_data_path`      | Path of the written `meta-data`.                                                                                                                       |
| `network_config_path` | null when no network configuration is set.                                                                                                             |
| `instance_id`         | Cloud-init instance ID. It changes when the seed content changes.                                                                                      |
| `seed_path`           | null unless seed_format is set. Attach the .iso to a VM, mount the .img as a floppy on a BMC, or serve the three files over HTTP for Redfish installs. |

## Resources Created

- `local_sensitive_file.user_data`
- `local_file.meta_data`
- `local_sensitive_file.network_config`
- `terraform_data.seed`
- `terraform_data.seed_cleanup`

## Notes

- `rescue_password_hash` is a sha512crypt hash, never a plain password: `openssl passwd -6`. `user-data` and `network-config` are written with mode 0600, and the hash is in the Terraform state.
- The `output_dir` holds `user-data`, `meta-data` and `network-config`, and `user-data` carries the rescue password hash and the SSH keys, so serve it over HTTP only on a network you trust and keep the directory out of git. The built seed goes to `seed_dir`, by default the parent of `output_dir`, so serving `output_dir` over HTTP does not publish it. It is written with mode 0600 and built in a temporary file first, so a failed build never leaves a half-written seed. A changed seed replaces the old file only after the build succeeds, except that Terraform removes the old file when it replaces the resource.
- When `network_devices` and `network_config` are both empty, no `network-config` is written and the host uses DHCP.
- Wi-Fi passwords end up in `network-config`, `user-data` and the state. Pass them as sensitive values.
- `seed_format = "iso"` needs `xorriso`, `mkisofs`, `genisoimage` or `hdiutil` on the machine that runs Terraform.
- `seed_format = "img"` builds a 1.44 MB FAT12 floppy image for a BMC's virtual floppy, such as iLO. It needs `mformat` and `mcopy` from mtools (`brew install mtools`), or `hdiutil` on macOS, and the build fails when `user-data`, `meta-data` and `network-config` do not fit in 1440 KiB. BMCs pick the device type from the `.img` extension, so keep the extension when you serve it and mount it with `seed_url` in [`machine/redfish`](redfish/README.md).
- If you run Terraform with `sudo`, give the output directory back to your own user afterwards with `chown -R`, so you can serve and clean it.
- The `admin` user's primary group is `admin`. Ubuntu cloud images already ship that group, and creating the user fails there without it.
- Password logins over SSH are off (`ssh_pwauth: false` and `PasswordAuthentication no`), `ubuntu` and `rescue` are denied, and sshd restarts on first boot to read the drop-ins. The `rescue` account only works on the console.
- `sysctls` is empty by default. A host that runs `service/bind` with `network_mode = "host"` needs `{ "net.ipv4.ip_unprivileged_port_start" = "53" }`, which lets every unprivileged user bind ports 53 and up.
- In `autoinstall` mode `data_disk` is wiped (`wipefs --all`, `pvcreate --yes`) during the install, so double-check the device path. It must differ from `install_disk`.
- In `cloud-init` mode `data_disk` is claimed on first boot by `/usr/local/sbin/claim-data-disk`, which never wipes. It does nothing when `openebs-vg` already exists, and it refuses a disk that holds a filesystem, partition table, volume or partitions, which `cloud-init status` then reports as an error. Device names can change between boots, so prefer a `/dev/disk/by-id/` path.
