# Redfish

The [`machine/redfish`](../machine/redfish/README.md) module installs an operating system through a host's BMC. It mounts an installer ISO as virtual media, restarts the host and waits for it to report that the install is over. It uses standard Redfish calls only, so one module drives physical servers and emulated ones.

| Target     | BMC                                                                         | `system_id`                      |
| ---------- | --------------------------------------------------------------------------- | -------------------------------- |
| Bare metal | HPE iLO, OpenBMC and other Redfish BMCs                                     | The system Id, or `null` for one |
| Virtual    | [sushy-tools](https://docs.openstack.org/sushy-tools/latest/), over libvirt | The libvirt domain name or UUID  |

Render the host's seed first, with the [machine seed guide](usage-machine.md).

## Prerequisites

- `uv` on the machine that runs Terraform.
- An HTTP server the BMC can reach, serving the installer ISO and, optionally, a seed image. The BMC fetches them itself.
- A route from the installed host back to `phone_home_url`, if you use phone-home.
- A host whose firmware boots from virtual media, because the module never changes the boot order.

## Credentials

The BMC endpoint and login come in through variables. `.example.env` has the same five names for every kind of BMC (the login, and the two URLs the BMC and the host use), so keep one block uncommented:

```bash
export TF_VAR_endpoint=    # base URL of the BMC, such as https://192.0.2.5
export TF_VAR_username=
export TF_VAR_password=
export TF_VAR_media_url=   # where the ISO is served, such as http://192.0.2.10:8080
export TF_VAR_home_url=    # where the installed host calls back: http, explicit port, such as http://192.0.2.1:8123
```

## Install a host

```hcl
variable "endpoint" {
  type = string
}

variable "username" {
  type = string
}

variable "password" {
  type      = string
  sensitive = true
}

variable "media_url" {
  type = string
}

variable "home_url" {
  type = string
}

module "instance" {
  depends_on = [module.machine] # the seed first
  source     = "git::https://github.com/labsonline/devbox.git//machine/redfish?ref=main"

  endpoint     = var.endpoint
  username     = var.username
  password     = var.password
  # insecure_tls = true # only for an isolated BMC with a self-signed certificate: it turns off certificate and host name checks,
  #                      # so the login is open to a man in the middle. Prefer trusting the BMC certificate.

  system_id       = "0c2c8df9-44b0-45de-b87c-e2702972ccb3"
  reset_type      = "PowerCycle"
  request_timeout = 90

  media_url           = "${var.media_url}/ubuntu.iso"
  seed_url            = "${var.media_url}/seed.img" # the seed, built with seed_format = "img"
  phone_home_url      = local.phone_home # the seed's token URL, see the machine guide
  phone_home_hostname = local.name

  reinstall_token = "2026-12-19" # bump to reinstall
}
```

The seed has to reach the installer, so the example mounts it next to the ISO (see [below](#a-seed-image-next-to-the-iso)). A stock Ubuntu ISO reads an autoinstall seed but asks for confirmation unless its kernel command line has `autoinstall`, so an unattended install needs an ISO that sets it.

`phone_home_url` and `phone_home_hostname` must match the seed's `phone_home_url` and `hostname`: the module listens on that URL while it waits, and counts only a call from that host (first label, case-insensitive). `phone_home_hostname` is required with `phone_home_url`, and the last segment of the URL should be an unguessable token (the [machine guide](usage-machine.md) creates one with `random_id`): the listener is not authenticated, so anything that knows the URL and the host name can end the wait and eject the media early. This example shares a root with the seed, so `local.phone_home` and `local.name` are the ones the machine guide defines.

### A seed image next to the ISO

`seed_url` mounts a cloud-init NoCloud image (volume label `cidata`) as a floppy or USB stick beside the ISO. `seed_slot` picks the virtual media slot, and `media_slot` the ISO's:

```hcl
seed_url = "${var.media_url}/seed.img"
```

`seed_url` must be a FAT image whose name ends in `.img`, because BMCs choose the device type from the extension. An ISO such as `seed.iso` does not fit. The [seed module](usage-machine.md) builds the image itself: set `seed_format = "img"` and serve the file that its `seed_path` output names. It is a 1.44 MB FAT12 floppy, which is what an iLO virtual floppy takes, and the build fails if `user-data`, `meta-data` and `network-config` do not fit. It needs mtools or, on macOS, `hdiutil`; this repository tested the build with stub tools and `hdiutil`, not on a BMC.

```hcl
module "machine" {
  source      = "git::https://github.com/labsonline/devbox.git//machine?ref=main"
  seed_format = "img"
  # ...
}
```

Serve `seed.img` next to the ISO. How the installer finds its seed depends on your ISO: bake the seed into the ISO, mount it with `seed_url`, or serve the files in the seed's `output_dir` over HTTP and point the installer at them.

### Without an installer ISO

`media_url` is optional. Leave it unset, or empty as in `TF_VAR_media_url=`, to mount no ISO: the module still mounts `seed_url` when set, restarts the host and waits for the signal. With neither URL it only restarts the host, and a missing signal is a warning. Both take `http(s)` URLs; a file path such as `/var/lib/libvirt/boot/seed.iso` is rejected.

Examples that build a URL as `"${var.media_url}/ubuntu.iso"` need `var.media_url` to be set.

### Waiting by SSH

For a host without cloud-init, or with a static address, wait for TCP port 22 instead of a phone-home. Set one signal, never both:

```hcl
wait_for_host = "10.0.10.2"
```

## Bare metal

Use the BMC's own address and account. Servers that report several systems need `system_id`, which `discover` lists:

```bash
export REDFISH_URL=https://192.0.2.5
export REDFISH_USERNAME=admin
read -rs REDFISH_PASSWORD && export REDFISH_PASSWORD   # not typed into the shell history
# export REDFISH_INSECURE=true                         # only for a BMC with a self-signed certificate, on a trusted network
uv run --script machine/redfish/files/redfish.py discover
```

`discover` prints the systems and the CD and DVD virtual media slots as JSON. Copy the Id into `system_id`, and the slot into `media_slot` when the first one that supports CD or DVD is not the right one.

> [!WARNING]
> `ForceRestart`, the default `reset_type`, restarts the host immediately. Install only on hosts you mean to reinstall, and check `system_id` against the host you intend.

## Virtual machines with sushy-tools

sushy-tools exposes libvirt domains as Redfish systems. Point `endpoint` at it, and use the domain name or UUID as `system_id`. It lists many domains slowly, so raise `request_timeout`:

```hcl
endpoint        = "http://192.0.2.10:8000"
system_id       = "node-01"
request_timeout = 90
```

> [!NOTE]
> sushy-tools was the test target for this module, not a production setup. Install and configure it from its [documentation](https://docs.openstack.org/sushy-tools/latest/); this repository does not manage it.

## Reinstall a host

A normal apply never reinstalls. Power the host off, change `reinstall_token` to a new value, and apply. A host that is still on is left alone with a warning, because nothing here changes the boot order and a restart would only boot the installed disk. To force a running host off first, set `power_off_before_install = true`; it loses unsaved state.

```hcl
reinstall_token = "2026-12-20"
```

The module mounts the media again, restarts the host and waits. `install_id` changes whenever an install ran, so use it in `depends_on` or `triggers_replace` of anything that needs the installed host, such as the [k0s cluster](usage-cluster.md#k0s).

## After the install

With `eject_after_install` on (the default), the module ejects the ISO and the seed image once the install-finished signal arrives, so a later reboot cannot start the installer again. If this run mounted media and the signal does not arrive within `wait_timeout`, the apply fails and the media stay mounted for inspection (Terraform taints the resource, so the next apply installs again). A host that was left alone, because it was already on, only gets a warning.
