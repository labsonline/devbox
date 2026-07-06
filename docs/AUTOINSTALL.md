# Auto Install

Unattended Ubuntu installation via cloud-init's NoCloud datasource: the
autoinstall answers live in `config/cidata/user-data` (with its
companion `config/cidata/meta-data`), packed into a seed ISO labelled
`cidata` that the installer picks up as a second attached volume. This
is the first step of the **persistent** sandbox path (see
[RUNBOOK.md](RUNBOOK.md)): install k0s on the resulting VM per
[CLUSTER.md](CLUSTER.md), then run the infra services directly inside
the VM from the root [compose.yaml](../compose.yaml).

## Render the answers

Both files are rendered on the host from templates (same pattern as
`config/bind` and `config/frr`; the rendered files are gitignored).
`user-data` is rendered with yq: it substitutes `${VAR}` in every
string scalar — the CA PEMs arrive whole from `pki/` via env vars, so
there is no indentation or `$`-mangling risk — and prunes the CA
write_files/runcmd stanzas when the `CIDATA_CA_*_PEM` vars are empty.
`meta-data` uses scoped envsubst:

```sh
cp config/provision.example.env config/provision.env   # fill in hashes
set -a; source config/provision.env; set +a
yq '(.. | select(tag == "!!str")) |= envsubst(nu) |
  with(select(strenv(CIDATA_CA_ROOT_PEM) == "");
    del(.autoinstall["user-data"].write_files[] | select(.path == "/usr/local/share/ca-certificates/ca-root.crt"))) |
  with(select(strenv(CIDATA_CA_INTERMEDIATE_PEM) == "");
    del(.autoinstall["user-data"].write_files[] | select(.path == "/usr/local/share/ca-certificates/ca-intermediate.crt"))) |
  with(select(strenv(CIDATA_CA_ROOT_PEM) == "" and strenv(CIDATA_CA_INTERMEDIATE_PEM) == "");
    del(.autoinstall["user-data"].runcmd[] | select(. == "update-ca-certificates")) |
    del(.autoinstall["user-data"].runcmd | select(length == 0)))' \
  config/cidata/user-data.tmpl >config/cidata/user-data
envsubst '${CIDATA_INSTANCE_ID} ${CIDATA_HOSTNAME}' \
  <config/cidata/meta-data.tmpl >config/cidata/meta-data
```

## Build the seed ISO

```sh
# Generate seed.iso for autoinstall
mkisofs -output hack/seed.iso -volid cidata -joliet -rock \
  config/cidata/meta-data config/cidata/user-data
```

The `cidata` volume ID is mandatory — cloud-init only probes ISOs with
that label. Attach `hack/seed.iso` alongside the Ubuntu installer ISO
and boot; the install proceeds without prompts.
