# Auto Install

Unattended Ubuntu installation via cloud-init's NoCloud datasource: the
autoinstall answers live in `config/cidata/user-data` (with its
companion `config/cidata/meta-data`), packed into a seed ISO labelled
`cidata` that the installer picks up as a second attached volume. This
is the first step of the **persistent** sandbox path (see
[RUNBOOK.md](RUNBOOK.md)): run the infra services directly inside the
resulting VM from their compose stacks under `config/`, then install
k0s per [CLUSTER.md](CLUSTER.md).

## Render the answers

Both files are rendered on the host from templates (same pattern as
`config/bind` and `config/frr`; the rendered files are gitignored).
`user-data` is rendered with yq, which substitutes `${VAR}` in every
string scalar. `meta-data` uses scoped envsubst. `provision.env` refers
to `DOMAIN_NAME`, so export it first:

```sh
cp config/provision.example.env config/provision.env   # fill in hashes
export DOMAIN_NAME=sandbox.testplay.io
set -a; source config/provision.env; set +a
yq '(.. | select(tag == "!!str")) |= envsubst(nu)' \
  config/cidata/user-data.tmpl >config/cidata/user-data
envsubst '${CIDATA_INSTANCE_ID} ${CIDATA_HOSTNAME}' \
  <config/cidata/meta-data.tmpl >config/cidata/meta-data
```

## What gets installed

- Ubuntu on the whole `CIDATA_INSTALL_DISK` (`direct` layout; the
  example uses `/dev/nvme0n1`, a virtio VM usually has `/dev/vda`)
- An `admin` user with your SSH key, and a `rescue` console user
- Base packages only

The template keeps several features commented out, so the installed VM
does **not** have them:

- Docker: install it afterwards per [DOCKER.md](DOCKER.md)
- The internal CA in the trust store: import it per the
  [runbook](RUNBOOK.md#trust-the-internal-ca)
- The `openebs-vg` volume group on `CIDATA_DATA_DISK`, and the HWE kernel

## Build the seed ISO

```sh
# Generate seed.iso for autoinstall
mkisofs -output hack/seed.iso -volid cidata -joliet -rock \
  config/cidata/meta-data config/cidata/user-data
```

The `cidata` volume ID is mandatory — cloud-init only probes ISOs with
that label. Attach `hack/seed.iso` alongside the Ubuntu installer ISO
and boot; the install proceeds without prompts.
