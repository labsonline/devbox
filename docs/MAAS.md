# MaaS

Alternate machine-provisioning path to the [Redfish](REDFISH.md) walkthrough:
instead of driving the sushy-tools BMC endpoints directly, MAAS owns
discovery, OS install, and network config for the libvirt "bare metal"
nodes, calling the same Redfish endpoints under the hood. See the
[KCM.md](KCM.md) note on MAAS-provisioned kcm for how the two paths
interact.

## Environment

```sh
cp example.env .env   # fill in MAAS_API_KEY
set -a; source .env; set +a
```

`MAAS_URL`, `MAAS_PROFILE`, and `MAAS_API_KEY` come from `.env`; `MAAS_URL`
is the region controller's API endpoint, `MAAS_PROFILE` the local CLI login
name to associate with the key. They are used *after* the admin user below
exists — `MAAS_USERNAME`/`MAAS_PASSWORD` are one-time bootstrap credentials
for creating that user and are not part of `.env`; export them inline (or
generate the API key from the UI instead) before running `maas init`.

## Snap

```sh
# install maas
sudo snap install maas maas-test-db

# initialize maas — MAAS_USERNAME/MAAS_PASSWORD are one-time bootstrap
# credentials, exported inline, not part of .env
export MAAS_USERNAME=admin
export MAAS_PASSWORD=<bootstrap password>
sudo maas init region+rack --admin-user=$MAAS_USERNAME --admin-password=$MAAS_PASSWORD

# after init, log in the CLI with the API key from MAAS_API_KEY/.env
# (Settings > API keys in the UI, or `sudo maas apikey --username=$MAAS_USERNAME`)
maas login $MAAS_PROFILE $MAAS_URL $MAAS_API_KEY
```

> [!NOTE]
> Production sizing, HA, and external PostgreSQL are not yet documented
> here — this covers the single-snap lab setup only.
