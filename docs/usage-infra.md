# Infrastructure

The infra root runs the services the rest of the sandbox leans on. A core stack is always there: the key manager ([Cosmian](../service/cosmian/README.md)) and the edge proxy ([Traefik](../service/traefik/README.md)), plus the certificates they need. An optional stack adds [BIND](../service/bind/README.md) for DNS, [NetBird](../service/netbird/README.md) for the VPN and [FRR](../service/frr/README.md) for BGP.

| Service | Role                                              | Stack    |
| ------- | ------------------------------------------------- | -------- |
| Cosmian | Key manager with an HSM behind it, password login | Core     |
| Traefik | TLS edge for `kms.<domain>` and `vpn.<domain>`    | Core     |
| BIND    | Authoritative DNS with RFC 2136 updates           | Optional |
| NetBird | Self-hosted VPN management and dashboard          | Optional |
| FRR     | BGP router that the cluster peers with            | Optional |

Start with the [certificates guide](usage-certs.md): this root consumes `module.certs` and `module.acme`. The pieces of one root, `infra/`, follow.

## Core stack

Cosmian takes the internal CA and its leaves, and publishes `kms.<domain>` through Traefik:

```hcl
module "cosmian" {
  source = "git::https://github.com/labsonline/devbox.git//service/cosmian?ref=main"

  tls = {
    ca          = module.certs.ca_bundle
    server_cert = module.certs.certificates["cosmian"].cert
    server_key  = module.certs.certificates["cosmian"].key
    client_cert = module.certs.certificates["cosmian_client"].cert
    client_key  = module.certs.certificates["cosmian_client"].key
    auth_cert   = module.certs.certificates["cosmian_auth"].cert
    auth_key    = module.certs.certificates["cosmian_auth"].key
  }

  token_pin     = var.token_pin
  p12_password  = var.p12_password
  domain_name   = "sandbox.example.com"
  network_label = "com.example.cosmian"
}
```

Traefik serves the public wildcard certificate and passes the KMS ports through:

```hcl
module "traefik" {
  source = "git::https://github.com/labsonline/devbox.git//service/traefik?ref=main"

  domain_name = "sandbox.example.com"
  certificate = module.acme.certificate # the wildcard
  kms_ca      = module.certs.ca_bundle  # the CA that signed Cosmian's server certificate
  kms_network = module.cosmian.network_name
  docker_gid  = "0" # Docker Desktop; on Linux: stat -c %g /var/run/docker.sock
}
```

> [!WARNING]
> Traefik mounts the Docker socket to discover routers, and access to that socket is root on the host. Use the real group id of the socket on Linux instead of `0`, and do not publish the Traefik dashboard or API. On the Apple backend there is no socket and the routes are explicit. The KMS passthrough ports (9998 and 5696) listen on `bind_address`, which defaults to `127.0.0.1`: set it to a LAN address only when other machines must reach the KMS. The `api_url` output still says `localhost` then, so set the `url` of the `kms` output to a name that resolves to that address and that the KMS certificate covers, as shown below.

Export what other roots need, such as the KMS URL and the admin client credentials that the [key management guide](usage-kms.md) uses:

```hcl
output "kms" {
  value = {
    url  = module.cosmian.api_url # localhost; with a LAN bind_address use "https://kms.sandbox.example.com:9998"
    ca   = abspath(module.certs.files.ca)
    cert = abspath(module.certs.files.certs["cosmian_client"])
    key  = abspath(module.certs.files.keys["cosmian_client"])
  }
}
```

The variables for this root are `token_pin`, `p12_password` and `cloudflare_api_token`, all `sensitive`. Apply it:

```bash
cd infra
terraform init
terraform apply
```

Afterwards, `https://kms.sandbox.example.com` serves the Cosmian UI once DNS resolves the name to the host running Traefik.

## Optional stack

Put the optional services in a child module and switch it with one variable. The core root stays valid with the optional stack off.

```hcl
variable "enable_optional" {
  type    = bool
  default = false
}

module "optional" {
  source = "./optional"
  count  = var.enable_optional ? 1 : 0

  auth_secret    = var.auth_secret
  encryption_key = var.encryption_key
  rndc_secret    = var.rndc_secret
  tsig_secrets   = var.tsig_secrets
}
```

In `optional/`, BIND, NetBird and FRR are plain module calls:

```hcl
module "bind" {
  source = "git::https://github.com/labsonline/devbox.git//service/bind?ref=main"

  zone         = "sandbox.example.com"
  ns_ipv4      = "127.0.0.1"
  network_mode = "bridge" # Docker Desktop
  tsig_secrets = var.tsig_secrets
  rndc_secret  = var.rndc_secret
}

module "netbird" {
  source = "git::https://github.com/labsonline/devbox.git//service/netbird?ref=main"

  domain_name    = "sandbox.example.com"
  subnet         = "172.30.0.0/24"
  network_label  = "com.example.netbird"
  auth_secret    = var.auth_secret
  encryption_key = var.encryption_key
}

module "frr" {
  source = "git::https://github.com/labsonline/devbox.git//service/frr?ref=main"

  router_id       = "10.20.0.1"         # the kind gateway of the address plan
  listen_ranges   = ["10.20.0.0/16"]    # the nodes that may peer
  accept_networks = ["172.30.255.0/24"] # the LoadBalancer pool: nothing else is installed
}
```

NetBird lives behind Traefik, so the optional module exports the two values Traefik needs, and the core root reads them with `one()` because the module has `count`:

```hcl
# optional/output.tf
output "netbird_network" {
  value = module.netbird.network_name
}

output "netbird_address" {
  value = module.netbird.trusted_proxy
}
```

```hcl
# in the traefik module
netbird_network = one(module.optional[*].netbird_network)
netbird_address = one(module.optional[*].netbird_address)
```

Declare the variables the optional module takes (`auth_secret`, `encryption_key`, `rndc_secret`, `tsig_secrets`) as `sensitive` with `default = null` in the core root, so a core-only run needs none of them. Enable the stack with `TF_VAR_enable_optional=true`.

### What each optional service needs

- **BIND** needs `rndc_secret` and the three TSIG secrets (`terraform`, `externaldns`, `certmanager`). Delegate a subdomain to another DNS server with `static_ns`. With Docker Desktop, `network_mode = "bridge"` publishes port 53 on `publish_address`. If something on the Mac already listens on port 53 on every address (mDNSResponder does on some, see `sudo lsof -nP -i :53`), a container cannot publish it: set `publish_port` to a free port such as `5300`, and give anything that queries BIND (the ACME pre-check, cert-manager, ExternalDNS) that port. Do not forward public DNS traffic to BIND in bridge mode: every published connection looks local to it, so it becomes an open recursive resolver. For a certificate from a public ACME CA such as Let's Encrypt, use the Cloudflare backend while BIND runs in bridge mode.
- **NetBird** needs `auth_secret`, an `encryption_key` and the Traefik wiring above. Without `encryption_key`, `nethsm` is required, and it also needs `generate_store_key = true` (or the current `encryption_key` to import): the module then generates a store key that stays wrapped by the NetHSM and out of the Terraform state. `generate_store_key` alone fails the plan.
- **FRR** needs the host address on the bridge that the cluster nodes use (`router_id`), the ranges that may peer (`listen_ranges`) and the prefixes it accepts from them (`accept_networks`: leave it empty and FRR installs every prefix a peer announces). See the [cluster guide](usage-cluster.md#bgp-with-frr) for the cluster's side.

## Apple backend

Pass `container_backend = "apple"` to every service and hand Traefik the routes that Docker would have discovered from labels:

```hcl
module "traefik" {
  # ...
  container_backend = "apple"
  routes            = merge(module.cosmian.traefik_routes, [for m in module.optional : m.netbird_routes]...)
}
```

`netbird_routes` is an output you add to the optional module that returns `module.netbird.traefik_routes`. Ports below 1024 need root on macOS: set `http_port` and `https_port` to higher values for an unprivileged run. See [Apple container](apple-container.md) for the differences.

## Tear down

`terraform destroy` stops at the named volumes, which hold the KMS data, the NetBird store and the DNS zone. The [runbook](runbook.md#teardown) explains how to remove them on purpose.
