# KCM

Provisioning for the `kcm` host (`kcm.testplay.io`) — the
[k0rdent](https://k0rdent.github.io/docs/) cluster-manager VM — and the
Redfish BMC emulator that lets libvirt VMs be managed like bare metal.
Three rendered configs under `config/` belong to this flow:

| File                    | Purpose                                                       |
| ----------------------- | ------------------------------------------------------------- |
| `config/cloudinit.yaml` | cloud-init user data: users, packages, cgroup delegation      |
| `config/netplan.yaml`   | `oam`/`pxe` interfaces, matched by MAC, dual-stack DHCP       |
| `config/emulator.conf`  | sushy-tools Redfish emulator (BMC for libvirt VMs on the Mac) |

The kcm VM boots Ubuntu with the cloud-init and netplan configs
supplied out of band (cloud-init's own network config is disabled — the
netplan file is authoritative). The `oam` interface is management (its
nameservers come from `NETPLAN_NAMESERVER*`), `pxe` is the
provisioning network for the machines kcm itself will drive.

> [!NOTE]
> When MAAS is part of the setup (for testing the CAPI MAAS provider),
> the kcm VM can be provisioned by MAAS instead of these cloud-init
> files — MAAS then owns the OS install and network config, and only
> the [emulator](#redfish-bmc-emulator) section below applies.

## Rendering

All three files render from templates with values from
`config/provision.env` (copy
[provision.example.env](../config/provision.example.env); the same env
feeds the [autoinstall](AUTOINSTALL.md) templates). Substitution is
scoped because the password hash contains `$`-sequences envsubst must
not touch:

```sh
cp config/provision.example.env config/provision.env   # fill in hashes
export DOMAIN_NAME=sandbox.testplay.io
set -a; source config/provision.env; set +a
envsubst '${CLOUDINIT_FQDN} ${CLOUDINIT_HOSTNAME} ${CLOUDINIT_PASSWORD_HASH} ${SSH_AUTHORIZED_KEY} ${DOMAIN_NAME}' \
  <config/cloudinit.yaml.tmpl >config/cloudinit.yaml
envsubst '${NETPLAN_OAM_MAC} ${NETPLAN_PXE_MAC} ${NETPLAN_OAM_GATEWAY} ${NETPLAN_OAM_GATEWAY_V6} ${NETPLAN_NAMESERVER} ${NETPLAN_NAMESERVER_V6} ${NETPLAN_SEARCH_DOMAIN}' \
  <config/netplan.yaml.tmpl >config/netplan.yaml
envsubst '${SUSHY_LISTEN_IP} ${SUSHY_LISTEN_PORT}' \
  <config/emulator.conf.tmpl >config/emulator.conf
```

Set `NETPLAN_OAM_MAC` and `NETPLAN_PXE_MAC` to the MAC addresses of the
VM's NICs: netplan matches interfaces by MAC and renames them to
`oam`/`pxe`. The committed [hack/kcm.xml](../hack/kcm.xml) defines two:

| MAC                 | Defined as                                   | Use for |
| ------------------- | -------------------------------------------- | ------- |
| `54:54:00:d4:0b:c7` | QEMU argument, `vmnet-shared` network `mgmt` | `oam`   |
| `54:54:00:9a:ae:44` | libvirt UDP interface, in the boot order     | `pxe`   |

`virsh domiflist kcm` does not list the NIC defined by a QEMU argument.

## Redfish BMC emulator

[sushy-tools](https://docs.openstack.org/sushy-tools/latest/) exposes
the local libvirt VMs as Redfish systems, so bare-metal-style tooling
(Metal3, k0rdent, CAPI providers) can power-cycle them and mount
virtual media as if they had real BMCs. The rendered `emulator.conf`
listens on `SUSHY_LISTEN_IP:SUSHY_LISTEN_PORT` (for example the Mac's
vmnet gateway, `192.168.105.1:8443`) with TLS and basic auth. It reads
`tls.crt`, `tls.key` and `htpasswd` from `/opt/sushy-tools/`, which you
provide; the `redfish` entry in
[config/cert.yaml](../config/cert.yaml) describes the certificate.

```sh
sushy-emulator --config config/emulator.conf
curl -k -u <user> https://192.168.105.1:8443/redfish/v1/Systems
```

The emulator talks to libvirt at `qemu:///system`. For managing a
remote hypervisor over SSH instead (URIs, ProxyJump, tunnels), see the
workspace guides below. For the full API walkthrough — mounting virtual
media, boot override, and power actions — see [REDFISH.md](REDFISH.md).

## References

- [Remote LibVirt Management](https://github.com/sanselme/workspace/blob/main/docs/libvirt.md)
  — `qemu+ssh://` URIs, ProxyJump, port-forwarding tunnels, virt-manager
- [Certificate Management](https://github.com/sanselme/workspace/blob/main/docs/certificate.md)
  — the cfssl CA workflow this repo's [PKI](../README.md#pki) mirrors
- [SSH Tunneling Guide](https://github.com/sanselme/workspace/blob/main/docs/ssh.md)
  — key setup, jump hosts, and forwarding used by the libvirt guide
