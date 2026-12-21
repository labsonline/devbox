# service/frr

**Module:** `service/frr`
**Source:** `git::https://github.com/labsonline/devbox.git//service/frr?ref=main`
**Requires:** Terraform >= 1.5; `docker` ~> 4.7

## Description

Runs an [FRRouting](https://frrouting.org/) BGP daemon that Kubernetes nodes peer with, so a cluster running Cilium's BGP control plane can advertise its LoadBalancer addresses to the sandbox host. FRR accepts sessions from any address in `listen_ranges` through a dynamic peer group, uses BFD, and re-advertises `advertise_networks` to its peers over both IPv4 and IPv6.

The container runs on the host network on the `docker` backend. Apple's `container` has no host networking, so on the `apple` backend FRR peers from its own address instead.

## Usage

```hcl
module "frr" {
  source = "git::https://github.com/labsonline/devbox.git//service/frr?ref=main"

  router_id     = "172.19.0.1"
  listen_ranges = ["172.19.0.0/16", "fc00:f853:ccd:e793::/64"]
}
```

## Inputs

| Name                 | Type           | Default    | Required | Description                                                                                                                                                |
| -------------------- | -------------- | ---------- | -------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `image_tag`          | `string`       | `"10.2.1"` | No       | FRR image tag (quay.io/frrouting/frr).                                                                                                                     |
| `hostname`           | `string`       | `"frr"`    | No       | Hostname that FRR reports.                                                                                                                                 |
| `router_id`          | `string`       | -          | Yes      | Host IPv4 address on the bridge the peers live on.                                                                                                         |
| `local_asn`          | `number`       | `64512`    | No       | ASN of this FRR instance. The cluster module's bgp.peer_asn defaults to the same number.                                                                   |
| `peer_asn`           | `number`       | `64513`    | No       | ASN of the peers, the cluster nodes. The cluster module's bgp.local_asn defaults to the same number.                                                       |
| `listen_ranges`      | `list(string)` | -          | Yes      | IPv4 and IPv6 CIDRs that may open a BGP session. They must not overlap or be a /0.                                                                         |
| `advertise_networks` | `list(string)` | `[]`       | No       | IPv4 and IPv6 prefixes to advertise to peers.                                                                                                              |
| `accept_networks`    | `list(string)` | `[]`       | No       | IPv4 and IPv6 prefixes that peers may announce to FRR, each also matching its more specific prefixes.                                                      |
| `bgp_password`       | `string`       | `null`     | No       | MD5 password (TCP-MD5) for BGP sessions with peers. Null disables authentication. Sensitive.                                                               |
| `container_backend`  | `string`       | `"docker"` | No       | Container backend: docker (the Docker API) or apple (Apple's container CLI, macOS). Apple has no host networking, so FRR peers from its own address there. |

## Outputs

| Name             | Description                                                                                                                                                                                                                                                                                               |
| ---------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `container_name` | Name of the FRR container.                                                                                                                                                                                                                                                                                |
| `unsupported`    | Settings the container backend cannot honour (empty on Docker); see the container/run module.                                                                                                                                                                                                             |
| `bgp`            | The cluster module's bgp object: local_asn (the cluster's, FRR's peer_asn), peer_asn (FRR's) and peer_ipv4 (FRR's router_id). Pass it as bgp = module.frr.bgp. On the apple backend FRR peers from its own container address, not from router_id, so set the cluster's peer_ipv4 to that address instead. |

## Resources Created

- `module.image`
- `module.frr`

## Notes

- The ASNs are from each side's point of view. FRR's `local_asn` and `peer_asn` default to 64512 and 64513, and the cluster module's `bgp.peer_asn` and `bgp.local_asn` default to the same two numbers, so the defaults of the two modules mirror each other. Change them on both sides together.
- `router_id` must be the host's address on the bridge the peers live on. For a `kind` cluster, that is the gateway of the `kind` network.
- Set `bgp_password` on both sides to enable TCP-MD5 authentication. With `null` the sessions are unauthenticated.
- The module uses `no bgp ebgp-requires-policy`, so FRR needs no route maps. By default it then installs every prefix a peer announces into the host's routing table, which on the `docker` backend (host networking, `CAP_NET_ADMIN`) is the host's own table. Set `accept_networks` to the prefixes the cluster may announce (its LoadBalancer pools) and FRR renders an inbound prefix list that denies the rest, for both address families. Keep `listen_ranges` narrow as well, and set `bgp_password`. It is a lab router, not a production edge.
- `advertise_networks` are originated as configured, whether or not the host has a route to them, so list only prefixes the peers should send here.
- `bgp_password` is part of the rendered configuration, so it is kept in the Terraform state: protect the state backend as you would the password.
- The container's health check runs `vtysh -c "show bgp summary json"`, so it proves that bgpd answers, not that a peer is established: dynamic peers cannot be waited for. Nor does it prove that FRR accepted the whole configuration: a rejected line is skipped and the container still turns healthy. Check `docker logs frr` (`container logs frr` on the `apple` backend) after an apply.
- FRR logs to stdout at the `informational` level, so its messages are in the container's logs.
- Repeated prefixes in `listen_ranges`, `advertise_networks` and `accept_networks` are rendered once, with host bits cleared.
- FRR 10.2 requests `CAP_SYS_ADMIN` alongside `CAP_NET_ADMIN` and `CAP_NET_RAW` when its daemons start, so the container keeps it; everything else is dropped.
