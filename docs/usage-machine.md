# Machine seed

The [`machine`](../machine/README.md) module renders the files an Ubuntu host reads on its first boot: `user-data`, `meta-data` and, when you describe the network, `network-config`. It builds no machine. [`machine/redfish`](usage-redfish.md) boots one from the seed, or you can attach the seed to a VM or serve it yourself.

## Choose a mode

| Mode          | Output                                                    | Use for                                               |
| ------------- | --------------------------------------------------------- | ----------------------------------------------------- |
| `cloud-init`  | Plain cloud-config (the default)                          | A cloud image or a VM image that already holds Ubuntu |
| `autoinstall` | Subiquity autoinstall `user-data`, with disks and storage | A bare-metal or ISO install that partitions the disk  |

## Render a seed

A bare-metal autoinstall seed for one host. The rescue password hash comes from `TF_VAR_rescue_password_hash`:

```hcl
variable "rescue_password_hash" {
  type      = string
  sensitive = true
}

variable "home_url" {
  type = string
}

# The phone-home listener is not authenticated, so the last segment of the URL is a secret token.
resource "random_id" "phone_home" {
  byte_length = 12
}

locals {
  output_dir = "${path.root}/.."
  name       = "node-01"
  phone_home = "${var.home_url}/${random_id.phone_home.hex}"
}

module "machine" {
  source = "git::https://github.com/labsonline/devbox.git//machine?ref=main"

  mode                 = "autoinstall"
  output_dir           = "${local.output_dir}/cidata"
  hostname             = local.name
  domain               = "example.com"
  rescue_password_hash = var.rescue_password_hash
  ssh_authorized_keys  = [file(pathexpand("~/.ssh/id_ed25519.pub"))]
  install_disk         = "/dev/vda"
  phone_home_url       = local.phone_home
  seed_format          = "iso"
}
```

Create the hash once with `openssl passwd -6`, and keep it in `.env`. `phone_home_url` is where the finished host announces itself, so [`machine/redfish`](usage-redfish.md) knows the install is over. Without `seed_format` the module writes only the three files. `seed_format = "iso"` also builds `seed.iso` (volume label `cidata`) and `seed_format = "img"` builds `seed.img`, a 1.44 MB FAT12 floppy image for a BMC's virtual floppy such as iLO. `seed_name` replaces the `seed` part of either name, for example `seed_name = "node-01"` gives `node-01.img`. Either file goes to `seed_dir`, by default one directory above `output_dir`, so serving `output_dir` over HTTP never publishes it. `iso` needs `xorriso`, `mkisofs`, `genisoimage` or `hdiutil`. `img` needs `mformat` and `mcopy` from mtools (`brew install mtools`), or `hdiutil` on macOS, and the build fails when the files do not fit in 1440 KiB.

Apply it:

```bash
cd machine
terraform init
terraform apply
ls ../cidata   # user-data  meta-data  network-config (when configured)
```

## Storage

In `autoinstall` mode, `install_disk` is the target disk. `storage_layout` is `direct` (plain partitions, the default), `lvm` or `zfs`, and `reset_partition` (default `8G`) sizes a recovery partition. A second disk for OpenEBS volumes goes in `data_disk`, which the install wipes and claims as the `openebs-vg` volume group. `kernel_flavor = "hwe"` selects the hardware-enablement kernel.

```hcl
install_disk   = "/dev/nvme0n1"
data_disk      = "/dev/nvme1n1"
storage_layout = "lvm"
kernel_flavor  = "hwe"
```

In `cloud-init` mode `data_disk` works too, without wiping: the first boot creates `openebs-vg` only on a blank disk, and leaves the disk alone when the volume group already exists. A disk that holds anything else is refused, and `cloud-init status` reports an error.

```hcl
data_disk = "/dev/vdb"
```

## Network

With no network settings the host uses DHCP. Describe devices in `network_devices`, keyed by device name. Ethernet devices are matched by MAC address and renamed to the key; bonds, bridges and VLANs refer to other keys:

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

For routing tables and source routing, set `network_policy`, keyed by a device in `network_devices`. The installed system gets it as `/etc/netplan/90-policy.yaml` and applies it on the first boot; the installer does not use it.

For anything the map cannot express, such as tunnels or dummy devices, pass raw netplan v2 YAML in `network_config`. It overrides `network_devices`. Wi-Fi passwords end up in the seed and the state: pass them as sensitive values.

## Trust, access and software

| Need                                  | Input                                                                    |
| ------------------------------------- | ------------------------------------------------------------------------ |
| Trust the sandbox CA on the host      | `ca_certificates`, one certificate per entry (below)                     |
| Docker on the host                    | `install_docker = true`, which adds the admin user to the `docker` group |
| SSH user certificates from the KMS CA | `ssh_ca_public_key`, see the [runbook](runbook.md#ssh-certificates)      |
| Listen on one address, or a port      | `ssh_listen = { port = 22, addresses = ["10.0.10.2"] }`                  |
| Extra denied SSH users                | `ssh_deny_extra_users`; `ubuntu` and `rescue` are always denied          |
| DNS and NTP                           | `dns_servers`, `dns_domains`, `ntp_servers`                              |
| More packages                         | `extra_packages`                                                         |

`ca_certificates` takes PEM text keyed by name, and each entry becomes `/usr/local/share/ca-certificates/<name>.crt`. The module installs it with `update-ca-certificates`. An SSH CA given in `ssh_ca_public_key` lands in `/etc/ssh/ca.pem` and is trusted through `TrustedUserCAKeys`.

Each entry must hold one certificate, and `module.certs.ca_bundle` holds two, so split it:

```hcl
ca_certificates = {
  for i, pem in regexall("(?s)-----BEGIN CERTIFICATE-----.+?-----END CERTIFICATE-----", module.certs.ca_bundle) :
  "sandbox-ca-${i}" => pem
}
```

For a VM on a Mac, `media_host` mounts the hypervisor's host share on `/media/host`, and `media_rosetta` mounts Rosetta on `/media/rosetta`.

## What the seed does

Beyond the install, the seed creates the admin user (primary group `admin`) with your SSH keys, turns SSH password logins off, locks `ubuntu` and `rescue` out of SSH (the `rescue` account works on the console only), restarts sshd on the first boot, and sets the timezone, locale and keyboard. `sysctls` is empty by default: a host that runs BIND in host network mode needs `{ "net.ipv4.ip_unprivileged_port_start" = "53" }`, which lets every unprivileged user bind ports 53 and up. In `autoinstall` mode `data_disk` is wiped during the install, so check the device path.

## Outputs

| Output                | Use                                                                                     |
| --------------------- | --------------------------------------------------------------------------------------- |
| `user_data_path`      | The written `user-data`                                                                 |
| `meta_data_path`      | The written `meta-data`                                                                 |
| `network_config_path` | The written `network-config`, or `null`                                                 |
| `seed_path`           | `<seed_name>.iso` or `.img`, or `null`; attach the ISO to a VM, or serve either to the BMC |
| `instance_id`         | Changes when the seed changes; use it as a trigger                                      |

> [!CAUTION]
> `user-data` and `network-config` hold secrets, and so does the Terraform state. Serve `output_dir` only on a network you trust, and remove it once the installs are done.
