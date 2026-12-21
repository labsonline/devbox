# MAAS

[MAAS](https://maas.io/) is an alternative to the Redfish modules for provisioning machines. Instead of driving a BMC and a seed yourself with [`machine`](../machine/README.md) and [`machine/redfish`](../machine/redfish/README.md), MAAS owns discovery, operating system installs and network configuration, and calls the same Redfish endpoints underneath. This repository does not automate MAAS. Use this page to stand up a lab instance, then register the hosts in MAAS.

For the path this repository supports, read the [redfish usage guide](usage-redfish.md).

## Install

A single-snap region and rack controller is enough for a lab:

```bash
sudo snap install maas maas-test-db

# Uses the database that maas-test-db runs, and asks for the MAAS URL.
sudo maas init region+rack --database-uri maas-test-db:///

# Prompts for the admin password, so it never reaches the command line or the shell history.
sudo maas createadmin --username=admin --email=admin@example.com
```

`maas createadmin` asks for the password when none is given. Passing `--password` puts it in the process list and in the shell history, so avoid it.

Create an API key under **Settings > API keys** in the web UI, or with `sudo maas apikey --username=admin`, then log the CLI in. Set the variables first: `MAAS_URL` is the region controller's API endpoint, `MAAS_PROFILE` is the local name for the CLI login, and `MAAS_API_KEY` is the key. Keep the key out of the repository.

```bash
export MAAS_URL='http://maas.example.com:5240/MAAS'
export MAAS_PROFILE=lab
read -rs MAAS_API_KEY && export MAAS_API_KEY
maas login "${MAAS_PROFILE}" "${MAAS_URL}" "${MAAS_API_KEY}"
unset MAAS_API_KEY
```

> [!NOTE]
> Production sizing, high availability and an external PostgreSQL are not covered here. The steps above were not run in this repository's test environment; see the upstream [MAAS documentation](https://maas.io/docs) for the details.
