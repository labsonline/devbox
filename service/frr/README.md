# service/frr

**Module:** `service/frr`
**Source:** `git::https://github.com/labsonline/devbox.git//service/frr?ref=main`
**Requires:** Terraform >= 1.4; `docker` ~> 4.7

## Description

Runs an [FRRouting](https://frrouting.org/) BGP daemon that Kubernetes nodes peer with, so a cluster running Cilium's BGP control plane can advertise its LoadBalancer addresses to the sandbox host. FRR accepts sessions from any address in `listen_ranges` through a dynamic peer group, uses BFD, and re-advertises `advertise_networks` to its peers over both IPv4 and IPv6.

The container runs on the host network on the `docker` backend. Apple's `container` has no host networking, so on the `apple` backend FRR peers from its own address instead.

## Usage

```hcl
module "frr" {
  source = "git::https://github.com/labsonline/devbox.git//service/frr?ref=main"

  router_id     = "172.19.0.1"
  listen_ranges = ["172.19.0.0/16", "fc00:f853:ccd:e793::/64"]

  # The cluster module's bgp object defaults to local_asn 64512 and peer_asn 64513,
  # so FRR takes them the other way round.
  local_asn = 64513
  peer_asn  = 64512
}
```

## Inputs

| Name                 | Type           | Default    | Required | Description                                                                                                                                                |
| -------------------- | -------------- | ---------- | -------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `image_tag`          | `string`       | `"10.2.1"` | No       | FRR image tag.                                                                                                                                             |
| `hostname`           | `string`       | `"frr"`    | No       | Hostname that FRR reports.                                                                                                                                 |
| `router_id`          | `string`       | -          | Yes      | Host IPv4 address on the bridge the peers live on.                                                                                                         |
| `local_asn`          | `number`       | `64512`    | No       | ASN of this FRR instance.                                                                                                                                  |
| `peer_asn`           | `number`       | `64513`    | No       | ASN that the peers (the cluster nodes) use.                                                                                                                |
| `listen_ranges`      | `list(string)` | -          | Yes      | IPv4 and IPv6 CIDRs that may open a BGP session.                                                                                                           |
| `advertise_networks` | `list(string)` | `[]`       | No       | IPv4 and IPv6 prefixes to advertise to peers.                                                                                                              |
| `bgp_password`       | `string`       | `null`     | No       | MD5 password (TCP-MD5) for BGP sessions with peers. Null disables authentication. Sensitive.                                                               |
| `container_backend`  | `string`       | `"docker"` | No       | Container backend: docker (the Docker API) or apple (Apple's container CLI, macOS). Apple has no host networking, so FRR peers from its own address there. |

## Outputs

| Name             | Description                                                                                             |
| ---------------- | ------------------------------------------------------------------------------------------------------- |
| `container_name` | Name of the FRR container.                                                                              |
| `bgp`            | Object with `local_asn`, `peer_asn` and `address` (the router ID), for the cluster's BGP configuration. |

## Resources Created

- `module.image`
- `module.frr`

## Notes

- The ASNs are from each side's point of view. FRR's `local_asn` must equal the cluster's `bgp.peer_asn`, and FRR's `peer_asn` must equal the cluster's `bgp.local_asn`. The defaults of the two modules are not mirrored, so set them explicitly when you use both.
- `router_id` must be the host's address on the bridge the peers live on. For a `kind` cluster, that is the gateway of the `kind` network.
- Set `bgp_password` on both sides to enable TCP-MD5 authentication. With `null` the sessions are unauthenticated.
- The module uses `no bgp ebgp-requires-policy`, so FRR accepts and advertises routes without route maps. It is a lab router, not a production edge.
