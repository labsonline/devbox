# Auto Install

Unattended Ubuntu installation via cloud-init's NoCloud datasource: the
autoinstall answers live in
[config/autoinstall/user-data](../config/autoinstall/user-data) (with its
companion [meta-data](../config/autoinstall/meta-data)), packed into a
seed ISO labelled `cidata` that the installer picks up as a second
attached volume. This is the first step of the **persistent** sandbox
path (see [RUNBOOK.md](RUNBOOK.md)): install k0s on the resulting VM per
[CLUSTER.md](CLUSTER.md), then run the infra services directly inside
the VM from the root [compose.yaml](../compose.yaml).

## Build the seed ISO

```sh
# Generate seed.iso for autoinstall
mkisofs -output hack/seed.iso -volid cidata -joliet -rock \
  config/autoinstall/meta-data config/autoinstall/user-data
```

The `cidata` volume ID is mandatory — cloud-init only probes ISOs with
that label. Attach `hack/seed.iso` alongside the Ubuntu installer ISO
and boot; the install proceeds without prompts.

## Roadmap

Services still to be baked into the autoinstalled host:

- [ ] add frr
- [ ] add bind
- [ ] add wireguard
