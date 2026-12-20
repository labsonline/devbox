# MAAS

[MAAS](https://maas.io/) is an alternative to the Redfish modules for provisioning machines. Instead of driving a BMC and a seed yourself with [`machine`](../machine/README.md) and [`machine/redfish`](../machine/redfish/README.md), MAAS owns discovery, operating system installs and network configuration, and calls the same Redfish endpoints underneath. This repository does not automate MAAS. Use this page to stand up a lab instance, then register the hosts in MAAS.

For the path this repository supports, read the [redfish usage guide](usage-redfish.md).

## Install

A single-snap region and rack controller is enough for a lab:

```bash
sudo snap install maas maas-test-db

# MAAS_USERNAME and MAAS_PASSWORD are one-time bootstrap credentials: export them inline.
export MAAS_USERNAME=admin
export MAAS_PASSWORD='<bootstrap password>'
sudo maas init region+rack --admin-user="${MAAS_USERNAME}" --admin-password="${MAAS_PASSWORD}"
```

Create an API key under **Settings > API keys** in the web UI, or with `sudo maas apikey --username="${MAAS_USERNAME}"`, then log the CLI in:

```bash
maas login "${MAAS_PROFILE}" "${MAAS_URL}" "${MAAS_API_KEY}"
```

`MAAS_URL` is the region controller's API endpoint and `MAAS_PROFILE` is the local name for the CLI login. Keep `MAAS_API_KEY` out of the repository.

> [!NOTE]
> Production sizing, high availability and an external PostgreSQL are not covered here. The steps above were not run in this repository's test environment; see the upstream [MAAS documentation](https://maas.io/docs) for the details.
