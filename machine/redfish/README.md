# machine/redfish

**Module:** `machine/redfish`
**Source:** `git::https://github.com/labsonline/devbox.git//machine/redfish?ref=main`
**Requires:** Terraform >= 1.6; `uv` on the machine that runs Terraform

## Description

Installs an operating system on a host through its BMC's Redfish API. The module mounts an installer ISO as virtual media (and optionally a seed image), restarts the host, then waits for an install-finished signal. It uses standard DMTF Redfish calls only and never changes the boot order, so the host's firmware must already boot from virtual media. It works against physical BMCs (iLO, OpenBMC) and against [sushy-tools](https://docs.openstack.org/sushy-tools/latest/), which emulates Redfish for libvirt VMs.

A Python helper, `files/redfish.py`, does the work through `local-exec`. The install runs once per `reinstall_token`: a plain `terraform apply` never reinstalls a host, and changing the token is the only thing that does. The install-finished signal is either a phone-home POST that the module listens for (`phone_home_url`, sent by the seed from [`machine`](../README.md)) or a TCP check on port 22 (`wait_for_host`). Once it arrives, the ISO and the seed image are ejected so a later reboot cannot start the installer again.

## Usage

```hcl
module "instance" {
  source = "git::https://github.com/labsonline/devbox.git//machine/redfish?ref=main"

  endpoint     = var.endpoint
  username     = var.username
  password     = var.password
  insecure_tls = true

  system_id           = "0c2c8df9-44b0-45de-b87c-e2702972ccb3"
  media_url           = "${var.media_url}/ubuntu.iso"
  phone_home_url      = "${var.home_url}/node-01"
  phone_home_hostname = "node-01"
  reset_type          = "PowerCycle"
  request_timeout     = 90

  reinstall_token = "2026-12-19" # bump to reinstall
}
```

Make the module wait for the seed so the host boots with its configuration:

```hcl
module "instance" {
  depends_on = [module.machine]
  # ...
}
```

## Inputs

| Name                  | Type     | Default          | Required | Description                                                                                                                                                   |
| --------------------- | -------- | ---------------- | -------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `insecure_tls`        | `bool`   | `false`          | No       | Skip verification of the BMC's TLS certificate. Needed for BMCs with self-signed certificates.                                                                |
| `endpoint`            | `string` | -                | Yes      | BMC base URL, for example https://10.0.0.5.                                                                                                                   |
| `username`            | `string` | -                | Yes      | BMC user name.                                                                                                                                                |
| `password`            | `string` | -                | Yes      | Sensitive.                                                                                                                                                    |
| `seed_url`            | `string` | `null`           | No       | Optional cloud-init NoCloud image (FAT, volume label cidata) mounted as a floppy or USB stick next to the ISO.                                                |
| `seed_slot`           | `string` | `null`           | No       | VirtualMedia member Id for the seed image. null picks the first free Floppy slot, then the first free USBStick slot. Never the ISO's slot.                    |
| `media_url`           | `string` | -                | Yes      | Installer ISO the BMC fetches itself.                                                                                                                         |
| `media_slot`          | `string` | `null`           | No       | VirtualMedia member Id. null picks the first slot that supports CD or DVD.                                                                                    |
| `reinstall_token`     | `string` | `"1"`            | No       | Changing it is the only thing that reinstalls the host.                                                                                                       |
| `system_id`           | `string` | `null`           | No       | Redfish system Id or Name (for example the libvirt domain name). null uses the only system and fails if there are several.                                    |
| `reset_type`          | `string` | `"ForceRestart"` | No       | Falls back to what the BMC allows. An off host gets On. PowerCycle is emulated as ForceOff then On when the BMC lacks it.                                     |
| `wait_for_host`       | `string` | `null`           | No       | Opt-in alternative to phone_home_url, for hosts without cloud-init or with a static address: the apply waits until TCP port 22 on this host name or IP opens. |
| `phone_home_url`      | `string` | `null`           | No       | Install-finished signal: an http://host:port/path URL this module listens on while it waits.                                                                  |
| `phone_home_hostname` | `string` | `null`           | No       | When set, only a phone-home from this host name counts (first label compared). Use the seed module's hostname.                                                |
| `eject_after_install` | `bool`   | `true`           | No       | Eject the ISO (and seed image) once phone_home_url is received or wait_for_host answers on port 22, so a later reboot cannot start the installer again.       |
| `wait_timeout`        | `number` | `900`            | No       | Seconds, for power-on and for the install-finished signal (phone-home or SSH).                                                                                |
| `request_timeout`     | `number` | `30`             | No       | Seconds to wait for each Redfish request. Raise it for slow BMCs such as sushy-tools listing many libvirt domains. Power actions always get at least 120.     |

## Outputs

| Name              | Description                                                                                                                |
| ----------------- | -------------------------------------------------------------------------------------------------------------------------- |
| `reinstall_token` | Token of the install that ran. local-exec cannot return values, so run `redfish.py discover` to inspect systems and slots. |
| `install_id`      | Changes whenever an install ran. Use it in depends_on or triggers of modules that need the installed host.                 |

## Resources Created

- `terraform_data.install`

## Notes

- A timeout while waiting for the install-finished signal is only a warning: a host that is already installed never signals, so it does not fail the apply.
- Set `phone_home_url` or `wait_for_host`, never both. A precondition rejects both, because the module does not race two signals.
- The BMC fetches `media_url` and `seed_url` itself, so both must be reachable from the BMC, not only from your workstation. Serve them over HTTP.
- `phone_home_url` is an `http://host:port/path` URL on an address the installed host can reach. The module listens there while it waits.
- Run `uv run --script machine/redfish/files/redfish.py discover` with `REDFISH_URL`, `REDFISH_USERNAME` and `REDFISH_PASSWORD` set (and `REDFISH_INSECURE=true` for a self-signed BMC) to list systems and virtual media slots when you need `system_id`, `media_slot` or `seed_slot`.
- `reset_type` falls back to what the BMC allows. A host that is off gets `On`, and `PowerCycle` is emulated as `ForceOff` then `On` when the BMC lacks it.
- Redfish credentials are in the Terraform state. Pass them through `TF_VAR_*` variables.
