# WireGuard

Generic containerized wg-easy (v15, dual-stack) for ephemeral
environments. The wg interface lives in the host (or podman machine VM)
netns, so clients reach whatever IPv4/IPv6 routes exist there — including
LoadBalancer routes installed by the companion [FRR stack](FRR.md).
Disposable, self-service road-warrior access; the production pattern
(VyOS-native wg, peers in `group_vars`) does not use this. Runs as the
`vpn` profile of the root [compose.yaml](../compose.yaml) (service name
`wireguard`) in both sandbox paths — on the container host for the
ephemeral kind environment, or directly inside the VM for the persistent
k0s environment. See [RUNBOOK.md](RUNBOOK.md#wireguard) for where it
fits in the full environment.

## Features

- Dual-stack tunnels: v4 + v6 client addresses (ULA), v4/v6 AllowedIPs
- wg interface in host netns: routes from FRR/Cilium apply to client traffic
- Self-service web UI with per-peer configs and QR codes
- Unattended setup via `INIT_*` (first start only); no wizard needed
- Default MASQUERADE kept for both families: cluster side needs no
  return-path awareness
- All values from `.env`; minimal capabilities; pinned image

## Installation

Run from the repo root. Substitute `podman compose` for `docker compose`
on podman hosts (see [PODMAN.md](PODMAN.md)).

```sh
cp example.env .env   # set WG_HOST, INIT_*, WG_IPV4_CIDR/WG_IPV6_CIDR, WG_ALLOWED_IPS
docker compose --profile vpn up -d
```

`INIT_*` applies only on first start with an empty `wg-data` volume —
remove `INIT_PASSWORD` from `.env` afterwards. To reconfigure from
scratch: `docker compose --profile vpn down -v`.

> [!CAUTION]
> `down -v` deletes the `wg-data` volume — every peer and its keys are
> gone, and clients must re-enroll.

## Usage

- UI: `http://127.0.0.1:51821` — published on loopback only (the UI is
  HTTP, `INSECURE=true`); reach it via SSH tunnel from elsewhere
- Verify: `docker compose --profile vpn exec wireguard wg show`
- Dual-stack check from a connected client: `ping <v4 LB IP>` and
  `ping6 <v6 LB IP>`

> [!WARNING]
> Only `WG_PORT/udp` (default 51820) should ever be reachable
> externally. Never re-publish the UI port on a non-loopback address —
> it serves plaintext HTTP with admin credentials.

## Development

For prod-faithful real client source IPs (no NAT): strip the MASQUERADE
rules from the interface hooks in the UI and set `FRR_ADVERTISE_NETWORK`
/ `FRR_ADVERTISE_NETWORK_V6` in the FRR stack to the client subnets.
`DISABLE_IPV6=true` is available for v4-only hosts.
