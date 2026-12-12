# Cosmian KMS

Key manager for the sandbox: [Cosmian KMS](https://docs.cosmian.com/key_management_system/)
with a local HSM, serving KMIP to clients such as
[OpenBao](OPENBAO.md#seal). It is served directly on the host and through
the shared [Traefik](TRAEFIK.md) ingress at `kms.${DOMAIN_NAME}`. The
stack is for development, not production.

## Features

- KMIP over mutual TLS on `5696`, HTTPS API and web UI on `9998`
- Three profiles, selected with `COMPOSE_PROFILES`:

| Profile       | Runs                               | Status                                      |
| ------------- | ---------------------------------- | ------------------------------------------- |
| `softhsm`     | Cosmian KMS + SoftHSM2             | Default; arm64 and amd64                    |
| `nethsm`      | Cosmian KMS + NetHSM test instance | amd64 only; untested                        |
| `nethsm-only` | NetHSM test instance alone         | For a Cosmian KMS running in the cluster    |

- Hardened KMS container: non-root `65532:65532` (a one-shot `setup`
  service chowns the volumes), `cap_drop: ALL`, `no-new-privileges`
- Certificates from the devbox CA, or a generated development PKI

## Configuration

```sh
cp config/cosmian/cosmian.example.env config/cosmian/cosmian.env
mkdir -p config/cosmian/certs
```

Fill in `DOMAIN_NAME`, `PKI_P12_PASSWORD`, `TOKEN_PIN` and, for the
NetHSM profiles, the three passphrases.

## Certificates

With `config/cosmian/certs` empty, the KMS generates a development PKI into
its `pki` volume: a one-year CA, and 30-day server and client certificates.
They are renewed seven days before they expire, on start or by restarting a
running KMS. After a renewal, copy the client files out again (see
[Usage](#usage)) and re-import `client.p12`. The CA is replaced when it has
less than 30 days left.

To use the devbox CA instead, generate the chain as described in the
[README](../README.md#pki) (regenerate `pki/openssl.json` if it predates
the `client` profile), then issue a server and a client certificate:

```sh
export DOMAIN_NAME=sandbox.testplay.io

for name in cosmian cosmian_client; do
  yq ".${name} | (..|select(tag == \"!!str\")) |= envsubst(nu)" config/cert.yaml -o json >"pki/${name}.json"
done

cfssl gencert -ca pki/intermediate.pem -ca-key pki/intermediate-key.pem \
  -config pki/openssl.json -profile server pki/cosmian.json |
  cfssljson -bare pki/cosmian
cfssl gencert -ca pki/intermediate.pem -ca-key pki/intermediate-key.pem \
  -config pki/openssl.json -profile client pki/cosmian_client.json |
  cfssljson -bare pki/cosmian_client

cp pki/intermediate-full.pem config/cosmian/certs/ca.pem
cp pki/cosmian.pem config/cosmian/certs/server.pem
cp pki/cosmian-key.pem config/cosmian/certs/server.key
cp pki/cosmian_client.pem config/cosmian/certs/client.pem
cp pki/cosmian_client-key.pem config/cosmian/certs/client.key
chmod 644 config/cosmian/certs/*.pem
# the private keys stay closed to other users; the KMS reads them by group
sudo chgrp 65532 config/cosmian/certs/*.key
chmod 640 config/cosmian/certs/*.key
```

The certificates are copied into the `pki` volume on every start, so
restart the KMS after renewing them.

> [!WARNING]
> Any client certificate from this CA with `CN=admin` is the KMS's HSM
> admin.

## Installation

The stack joins the external `cosmian` network, so
[Traefik](TRAEFIK.md#installation) must be up first. A host that still
has the `openbao` network from an earlier setup must remove it, because
the two use the same subnet:

```sh
docker network rm openbao
```

Start the stack:

```sh
docker compose --env-file config/cosmian/cosmian.env \
  -f config/cosmian/compose.yml up -d --build
```

To manage the stack with systemd, install
[config/cosmian/cn.cosmian.service](../config/cosmian/cn.cosmian.service).
The build reads `scripts/` and `tools/`, so copy them to the host and set
`COSMIAN_SCRIPTS_DIR=../scripts` and `COSMIAN_TOOLS_DIR=../tools` in
`cosmian.env` when the stack lives at `/opt/devbox/cosmian`:

```sh
sudo cp config/cosmian/cn.cosmian.service /etc/systemd/system/cn.cosmian.service
sudo systemctl daemon-reload
sudo systemctl enable --now cn.cosmian.service
```

The unit is meant for the `softhsm` and `nethsm` profiles.

A provisioned NetHSM starts locked after every restart. In both NetHSM
profiles, `nethsm-provisioner` stays running and unlocks it within a few
seconds.

## Usage

Copy the client certificate out of the container (use `cosmian-nethsm`
for the `nethsm` profile):

```sh
mkdir -p pki/cosmian-kms
for f in ca.pem client.pem client.key client.p12; do
  docker compose --env-file config/cosmian/cosmian.env \
    -f config/cosmian/compose.yml cp "cosmian-softhsm:/pki/$f" "pki/cosmian-kms/$f"
done
chmod 600 pki/cosmian-kms/client.key pki/cosmian-kms/client.p12
```

Check what the KMIP server offers:

```sh
uv run --python 3.12 --script tools/kmip_probe.py \
  --cert pki/cosmian-kms/client.pem \
  --key pki/cosmian-kms/client.key \
  --ca pki/cosmian-kms/ca.pem \
  versions
```

For the web UI, import `client.p12` (password `PKI_P12_PASSWORD`) into
the browser and open `https://localhost:9998/ui`.

> [!IMPORTANT]
> Traefik passes TLS for `kms.${DOMAIN_NAME}` through to the KMS, so
> client-certificate login also works there. The browser sees the KMS's own
> certificate, and the generated development one does not name this host:
> use [devbox CA certificates](#certificates) for it. Before exposing the
> host, check that it rejects requests without a client certificate.

The name `kms.${DOMAIN_NAME}` needs a DNS record pointing at the host,
such as one added to the [BIND](BIND.md) zone with `nsupdate`; the zone
template has no `kms` line.

## Development

The compose file, Dockerfile, `p11nethsm.conf`, `cosmian.example.env`
and the unit live in `config/cosmian/`; `cosmian.env` and `certs/` are
gitignored and must never be committed. The build also needs
[scripts/cosmian-entrypoint.sh](../scripts/cosmian-entrypoint.sh),
[scripts/cosmian-provision.sh](../scripts/cosmian-provision.sh) and
[tools/kmip_probe.py](../tools/kmip_probe.py).

> [!CAUTION]
> `down -v` deletes the stored keys, the key-encryption key and the HSM
> token.
