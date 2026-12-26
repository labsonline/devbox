# Runbook

This runbook takes you from nothing to a running sandbox: a cluster, the infra services around it, and the keys and certificates they use. It sequences the [usage guides](usage.md) and adds the glue between them. Pick an environment, follow it in order, then do the on-demand tasks you need.

This repository covers everything up to and including the cluster: certificates, the infra services, host provisioning and the Kubernetes distribution. The workloads that run on the cluster, such as external-dns, cert-manager and gateways, live in the separate [`kubebox`](https://github.com/labsonline/kubebox) repository, which has a runbook of its own. See [Hand off to the workloads](#hand-off-to-the-workloads).

## Table of contents

- [Architecture](#architecture)
- [Address plan](#address-plan)
- [Before you start](#before-you-start)
- [Local sandbox](#local-sandbox)
- [Persistent environment](#persistent-environment)
- [On-demand](#on-demand)
- [Trust the CA](#trust-the-ca)
- [Hand off to the workloads](#hand-off-to-the-workloads)
- [Teardown](#teardown)
- [Troubleshooting](#troubleshooting)

## Architecture

```mermaid
flowchart LR
  client[VPN client] -->|tcp 443| traefik[Traefik :80/:443]
  client -->|udp 3478 STUN| netbird
  le[Let's Encrypt] -->|udp+tcp 53| bind
  traefik -->|h2c / http| netbird[NetBird server + dashboard]
  traefik -->|tls passthrough| cosmian[Cosmian KMS :9998]
  cosmian -->|PKCS#11| hsm[SoftHSM2 or NetHSM]
  cluster[Cluster, Cilium] -->|eBGP| frr[FRR]
  workloads[Cluster workloads] -->|RFC 2136 TSIG| bind[BIND]
  frr -->|LoadBalancer routes| host[Host kernel]
```

Traefik is the edge: it terminates TLS for the dashboard and passes the KMS ports through unchanged. BIND serves the zone and takes dynamic updates from Terraform, ExternalDNS and cert-manager. FRR turns the cluster's LoadBalancer addresses into routes on the host.

## Address plan

The addresses below are the module defaults and the values the guides use. Change them together, because several modules must agree on them.

| What                                  | IPv4                                 | IPv6                 |
| ------------------------------------- | ------------------------------------ | -------------------- |
| Sandbox host (persistent environment) | `192.0.2.10`                         | none                 |
| kind network and gateway (FRR)        | `10.20.0.0/16`, `10.20.0.1`          | set with `subnet_v6` |
| FRR router id on the persistent host  | `192.0.2.10`                         | none                 |
| LoadBalancer pool (Cilium)            | `172.30.255.0/24`                    | `fd00:ff::/64`       |
| Pod subnet (k0s dual stack)           | `10.244.0.0/16`                      | `fd00:10:244::/112`  |
| Service subnet (k0s dual stack)       | `10.96.0.0/12`                       | `fd00:10:96::/108`   |
| NetBird network                       | `172.30.0.0/24` (Traefik is host 10) | none                 |
| Zone                                  | `sandbox.example.com`                |                      |

BGP uses two ASNs, and each module names them from its own side: FRR's `local_asn` is `64512` and its `peer_asn` is `64513`, and the cluster's `bgp.local_asn` is `64513` and its `bgp.peer_asn` is `64512`, so the defaults of the two modules mirror each other. The zone and addresses here are documentation placeholders: use a domain you control, and publicly delegate it if Let's Encrypt must validate against BIND.

## Before you start

On the machine that runs Terraform:

- Terraform 1.6 or later, `uv`, `kubectl`, and a container engine: Docker, [Podman](podman.md) or [Apple container](apple-container.md).
- `k0sctl` for the persistent environment.
- `yq` (mikefarah, v4), to read Terraform outputs in the commands below.
- A checkout of this repository next to your roots, as the [usage guide](usage.md#layout-of-a-root) lays out.
- A filled-in `.env`, loaded with `source .env`. Start from [`.example.env`](../.example.env), which marks which variables each stack needs.

Create the secrets once. Keep them in `.env` or a secret manager, and never in git:

```bash
openssl rand -base64 32   # rndc_secret, each TSIG secret, auth_secret, encryption_key
openssl passwd -6         # rescue_password_hash
```

## Local sandbox

The local sandbox runs on one workstation. It is the fastest way to try a change.

1. **Certificates.** Create the internal CA and the leaf certificates, then the public wildcard certificate. See the [certificates guide](usage-certs.md). If the public certificate is validated through BIND (RFC2136), BIND must already answer: apply the BIND service on its own first, or use the Cloudflare backend for this first run.
2. **Infrastructure.** Apply the infra root: Cosmian and Traefik, and with `TF_VAR_enable_optional=true` also BIND, NetBird and FRR. See the [infrastructure guide](usage-infra.md).

   ```bash
   cd infra
   terraform init
   terraform apply
   ```

   Check that Traefik and the KMS answer:

   ```bash
   docker logs traefik --tail 20     # no router conflicts (on the Apple backend: container logs traefik)
   curl --cacert ../pki/ca-bundle.pem -sS -o /dev/null -w '%{http_code}\n' "$(terraform output -json kms | yq -p json '.url')"
   ```

3. **Cluster.** Create it with kind, or with Apple's `container` on macOS. See the [cluster guide](usage-cluster.md).

   ```bash
   cd ../cluster
   terraform init
   terraform apply
   export KUBECONFIG="$PWD/../kubeconfig.yaml"
   kubectl get nodes
   ```

4. **DNS.** Create the records the services need. See [DNS records](#dns-records).

With the optional FRR and a k0s cluster that has `enable_bgp` (a k0s-only switch), sessions come up once the cluster has Cilium. On kind the peering is configured by the workload repository ([`kubebox`](https://github.com/labsonline/kubebox)) against the kind gateway of the [address plan](#address-plan). Expect one session per node in `show bgp summary` on FRR, and one host route per LoadBalancer address.

## Persistent environment

The persistent environment runs the services and a k0s cluster on real machines or VMs.

1. **Seed.** Render the install seed for each host. See the [machine seed guide](usage-machine.md).
2. **Install.** Boot each host from its seed through its BMC, and wait for it to phone home. See the [Redfish guide](usage-redfish.md). [MAAS](maas.md) is an alternative.
3. **Infrastructure.** Apply the infra root against the Docker engine on the sandbox host, as in the local sandbox. Set `install_docker = true` in the seed so the host has Docker, and point Terraform at it.
4. **Cluster.** Apply the cluster root with `distribution = "k0s"`. Cilium, OpenEBS and Envoy Gateway install as part of cluster creation. See [k0s](usage-cluster.md#k0s).

Let's Encrypt needs router port forwards of `53/udp` and `53/tcp` to the BIND host, plus `443` and `3478/udp` for NetBird, and a firewall allowance on macOS.

### Delegate the zone to BIND

When BIND is authoritative, delegate the zone to it at the parent, and verify the delegation end to end before you rely on it:

```text
sandbox.example.com.        NS    ns.sandbox.example.com.
ns.sandbox.example.com.     A     <public IP of the BIND host>
```

```bash
dig +trace sandbox.example.com SOA            # must land on your BIND
dig @1.1.1.1 ns.sandbox.example.com A         # public resolution of the glue
```

Set `ns_ipv4` on the BIND module to that public address, because it feeds the zone's NS glue record.

## On-demand

These tasks need the infra stack running. They are separate roots, so adding a key or a record never touches the infra state: `ondemand/dns` for records, `ondemand/kms` for keys, `ondemand/ca` for an issuing CA and the certificates issued from it, and `ondemand/gpg` for a release signing key. SSH certificates are the exception, because the `cosmian/kms` provider has no resource for an SSH CA, a role or a signature: they use `ckms`. `ckms` reads its configuration from the file named by `CKMS_CONF`, or `~/.cosmian/ckms.toml`, and authenticates with the `admin` client certificate from `pki/certs`.

### KMS keys

Create keys with Terraform in `ondemand/kms`, using the `cosmian/kms` provider and the `admin` client certificate. The [key management guide](usage-kms.md#create-keys-with-terraform) has the complete root.

```bash
cd ondemand/kms
terraform init
terraform apply
```

### DNS records

Create records through RFC 2136 with the `terraform` TSIG key, in `ondemand/dns`. Add an entry to create a record, and delete it to remove it:

```hcl
terraform {
  required_providers {
    dns = { source = "hashicorp/dns", version = "~> 3.4" }
  }
}

variable "tsig_secrets" {
  type      = map(string)
  sensitive = true
}

provider "dns" {
  update {
    server        = "127.0.0.1"
    key_name      = "terraform."
    key_algorithm = "hmac-sha256"
    key_secret    = var.tsig_secrets["terraform"]
  }
}

locals {
  zone = "sandbox.example.com"

  records = {
    kms     = { a = "192.0.2.10" }                          # Cosmian, behind Traefik on the host
    vpn     = { a = "192.0.2.10" }                          # NetBird, behind Traefik on the host
    sandbox = { a = "172.30.255.10", aaaa = "fd00:ff::10" } # a LoadBalancer address of the pool
  }
}

resource "dns_a_record_set" "this" {
  for_each = local.records

  zone      = "${local.zone}."
  name      = each.key
  addresses = [each.value.a]
  ttl       = 300
}

resource "dns_aaaa_record_set" "this" {
  for_each = { for name, r in local.records : name => r if can(r.aaaa) }

  zone      = "${local.zone}."
  name      = each.key
  addresses = [each.value.aaaa]
  ttl       = 300
}
```

The seeded zone holds only the name server record, so create `kms` and `vpn` here before you browse to them. Use the secrets from `TF_VAR_tsig_secrets`. In Docker Desktop, BIND listens on `127.0.0.1:53`.

### A CA held in the KMS

`pki/certs` keeps its CA keys in the Terraform state. When you want an issuing CA whose private key never leaves the KMS, create one in Cosmian with Terraform, and issue new certificates from it. The `pki/certs` CA stays the trust anchor of the sandbox: it is the `ca_bundle` that Cosmian, Traefik and the machines already trust, and a KMS-held CA created below is a standalone CA. `pki/certs` can sign an external CA's certificate request with its root ([`csrs`](usage-certs.md#signing-an-external-ca)), but getting such a request for a KMS-held key is the part that is not verified.

> [!NOTE]
> `ondemand/ca` passes `terraform validate` and `terraform plan` but was not applied against a live KMS in this repository's test environment. It follows Cosmian's [PKI documentation](https://docs.cosmian.com/key_management_system/use_cases/pki.html) and the `cosmian/kms` provider 0.1.1. Cosmian's page shows a CA created in the KMS and certificates issued from it. It does not show a certificate request that an external CA signs, so this repository cannot say how to make the KMS an intermediate under the `pki/certs` CA.

Create the root from the [key management guide](usage-kms.md#an-issuing-ca) and apply it. That makes an EC P-256 key pair in the KMS, activates it, and issues a self-signed CA certificate valid for five years. The CA key pair and certificate have `prevent_destroy`:

> [!WARNING]
> Provider 0.1.1 accepts `is_ca` but never sends it to the KMS, so the CA certificate carries no CA basic constraint, and clients, `openssl verify` included, reject the certificates issued from it. Use this root to try out keys that stay in the KMS, not as a CA that anything trusts.

```bash
cd ondemand/ca
terraform init
terraform apply
```

Issue a certificate by naming it in `leaves`. Each leaf gets its own key pair in the KMS and a certificate that the CA's private key signs, valid for 90 days unless you set `days`:

```bash
terraform apply -var 'leaves={web={cn="web.sandbox.example.com"}}'
terraform output leaf_certificate_ids
```

The provider returns IDs and no certificate text, so use Cosmian's `ckms` to read the certificates. Export the CA and the leaf as PEM:

```bash
ckms certificates export --certificate-id "$(terraform output -raw ca_certificate_id)" --format pem issuing-ca.pem
ckms certificates export --certificate-id "<leaf certificate id>" --format pem leaf.pem
```

Cosmian's page covers other algorithms too, including post-quantum ones. ML-KEM certificates cannot be self-signed and must be issued from a CA.

### SSH certificates

The KMS can act as an SSH CA, so hosts trust one key and users carry short-lived certificates instead of copying public keys around. The provider cannot manage an SSH CA, so this one uses `ckms` instead of an `ondemand` root.

> [!NOTE]
> These commands follow Cosmian's [SSH certificates guide](https://docs.cosmian.com/key_management_system/integrations/ssh_certificates_and_secret_rotation.html) and were not run in this repository's test environment.

Create the CA key, and print its public key. The CA key is an ECDSA P-256 key held by the KMS:

```bash
ckms ssh ca create
ckms ssh ca public-key > trusted_user_ca_keys
```

Define a role that says who may get which principals, and for how long:

```bash
ckms ssh role put developers \
  --allowed-principal alice db-admin \
  --allowed-user alice@example.com \
  --default-ttl 15m \
  --max-ttl 1h
```

Sign a user's public key. The KMS never sees the private key:

```bash
ssh-keygen -t ecdsa -b 256 -f "${HOME}/.ssh/id_ecdsa"
ckms ssh sign developers "$(cat "${HOME}/.ssh/id_ecdsa.pub")" \
  --principal alice --ttl 15m > "${HOME}/.ssh/id_ecdsa-cert.pub"
ssh-keygen -L -f "${HOME}/.ssh/id_ecdsa-cert.pub"
```

Hosts trust the CA through `sshd_config`. A host built from the [machine seed](usage-machine.md) gets it from `ssh_ca_public_key`, which writes `/etc/ssh/ca.pem` and the drop-in `TrustedUserCAKeys /etc/ssh/ca.pem`. For a host the seed did not build, install the public key file and add the line yourself:

```text
TrustedUserCAKeys /etc/ssh/trusted_user_ca_keys
```

A role is a policy in the KMS, and `sshd` never reads it. Limit which principals each account accepts on the host with `AuthorizedPrincipalsFile`. The KMS cannot revoke an SSH certificate, so keep `--max-ttl` short, and use `RevokedKeys` in `sshd_config` with a revocation list when you must cut one off early. Keep the clocks of hosts in sync, because `sshd` enforces the validity window.

### GPG release signing

The KMS can hold the key that signs releases, commits and tags. GnuPG reaches it through Cosmian's PKCS#11 library, so the private key never leaves the KMS.

> [!NOTE]
> These steps follow Cosmian's [release signing guide](https://docs.cosmian.com/key_management_system/integrations/gnupg/release_signing.html) and were not run in this repository's test environment. The guide was tested with GnuPG 2.2.40 and `gnupg-pkcs11-scd` 0.10.0 on Debian 12, and with `libcosmian_pkcs11.so` for Linux. `ondemand/gpg` passes `terraform validate` and `terraform plan` only, and its tag step, which runs `ckms`, is the least tested part. Cosmian also describes [Terraform integration](https://docs.cosmian.com/key_management_system/integrations/terraform.html).

Install `gnupg`, `gnupg-pkcs11-scd` and Cosmian's `libcosmian_pkcs11.so`. Create the signing key in the KMS with Terraform: an RSA key pair, a self-signed certificate for it, the access rights of the user that signs, and the `gnupg-card` tag that the Cosmian library uses to find the key. Create the root from the [key management guide](usage-kms.md#a-gpg-signing-key) and apply it, with the common name of the client certificate that GnuPG presents to the KMS:

```bash
cd ondemand/gpg
terraform init
terraform apply -var signer_user_id=release-signer
```

The key and certificate have `prevent_destroy`, because a destroyed signing key cannot sign again and its signatures stop verifying against a replacement.

Tell GnuPG's smart-card daemon about the library, and restart the agent:

```bash
cat > ~/.gnupg/gnupg-pkcs11-scd.conf <<'CONF'
providers cosmian
provider-cosmian-library /usr/lib/libcosmian_pkcs11.so
provider-cosmian-allow-protected-auth
CONF
echo "scdaemon-program /usr/bin/gnupg-pkcs11-scd" > ~/.gnupg/gpg-agent.conf
export CKMS_CONF=/etc/ckms.toml
gpgconf --kill gpg-agent
```

Make GnuPG learn the key, then generate an OpenPGP key over it with `gpg --batch --generate-key`, using the key grip that `gpg-connect-agent "SCD LEARN --force" /bye` reports. Verify that the key is card-backed, export the public key, and sign:

```bash
gpg --list-secret-keys --with-keygrip release@example.com   # marked with ">"
gpg --armor --export release@example.com > release.asc
git config user.signingkey release@example.com
git commit -S -m "release 1.0"
git tag -s -m "release 1.0" v1.0
```

The KMS must be reachable for every signature, so plan a break-glass key for outages. Distribute only `release.asc`: verifiers import it with `gpg --import` and check with `git verify-tag`. The guide also covers SSH-based Git signing, `apt` repositories and RPMs.

## Trust the CA

Import the sandbox CA so browsers and tools trust the certificates that `pki/certs` issues. The file is the `ca-bundle.pem` in the `pki/` directory that `output_dir` names: the intermediate CA followed by the root, not the root alone. No host does this automatically, except those whose seed lists the CA in `ca_certificates`.

> [!WARNING]
> A trusted sandbox CA can vouch for any host name, and its private keys sit in the Terraform state. Trust it only on machines you use for this sandbox, protect the state, and remove the CA when you are done (below).

**macOS** adds the root to the System keychain as a trusted root. It needs the root alone, and the bundle holds the intermediate first and the root second, so cut the second certificate out of it:

```bash
awk '/BEGIN CERTIFICATE/ { n++ } n == 2' pki/ca-bundle.pem > pki/root.pem
sudo security add-trusted-cert -d -r trustRoot \
  -k /Library/Keychains/System.keychain pki/root.pem
```

**Linux (Debian and Ubuntu)**:

```bash
# One certificate per .crt file, so the bundle is split.
awk '/BEGIN CERTIFICATE/ { n++ } n == 1' pki/ca-bundle.pem | sudo tee /usr/local/share/ca-certificates/sandbox-intermediate.crt >/dev/null
awk '/BEGIN CERTIFICATE/ { n++ } n == 2' pki/ca-bundle.pem | sudo tee /usr/local/share/ca-certificates/sandbox-root.crt >/dev/null
sudo update-ca-certificates
```

To remove the trust again, on macOS run `sudo security delete-certificate -c "<common name of the root>" /Library/Keychains/System.keychain`, and on Linux delete `sandbox-intermediate.crt` and `sandbox-root.crt` from `/usr/local/share/ca-certificates/` and run `sudo update-ca-certificates --fresh`.

The public wildcard certificate from Let's Encrypt needs no import.

## Hand off to the workloads

When `kubectl get nodes` shows the cluster ready, switch to the [`kubebox`](https://github.com/labsonline/kubebox) repository. It deploys external-dns and cert-manager (wired to BIND with the TSIG secrets from this repository), issuers, gateways, secrets, and the k0rdent `ServiceTemplate`. Give it:

- the cluster's kubeconfig, from `kubeconfig_path`;
- the TSIG secrets for `externaldns` and `certmanager`, from `TF_VAR_tsig_secrets`;
- the BIND address and zone, and the LoadBalancer pool from the [address plan](#address-plan).

Test a LoadBalancer after Cilium and FRR are up:

```bash
kubectl create deploy echo --image=ealen/echo-server:0.9.2 --port 80
kubectl expose deploy echo --type LoadBalancer --port 80
kubectl get svc echo   # an address from the pool
curl "http://<LoadBalancer address>/"
```

## Teardown

Destroy the roots in reverse order of creation:

```bash
cd ondemand/dns && terraform destroy
cd ../kms && terraform destroy       # keys have prevent_destroy in the guide's example: drop that block to delete a key on purpose
cd ../ca && terraform destroy        # the CA and its key have prevent_destroy: drop the block to delete them on purpose
cd ../gpg && terraform destroy       # same for the signing key; signatures made with it stop verifying against a new key
cd ../../cluster && terraform destroy
cd ../machine && terraform destroy
cd ../infra && terraform destroy
```

For a k0s cluster, `terraform destroy` removes the rendered files, and `k0sctl reset --config <output_dir>/cluster.yaml` resets the hosts. Remove the parent-zone delegation if the zone will not return.

The named volumes that hold the KMS data, the authentication data, the NetBird store, the DNS zone and the NetHSM test instance have `prevent_destroy`, so `terraform destroy` stops at the first one with an error. That is deliberate: they contain keys and tokens that cannot be recovered. To remove one on purpose, drop it from state, and then delete it with your engine:

```bash
terraform state list | grep volume          # find the volume resource
terraform state rm '<address of the volume resource>'
docker volume rm <volume name>
```

> [!CAUTION]
> Deleting the KMS volume destroys the stored keys and the SoftHSM2 token, deleting the NetBird volume deletes every peer and its keys, and deleting the BIND volume removes every dynamic record. None of this can be undone, so back them up first.

On the Apple backend, volumes are `container volume` objects: `terraform state rm` the resource, then `container volume rm <name>`.

## Troubleshooting

- **A container action failed on the Apple backend.** Read the driver log at `${TMPDIR}/container-driver.log`. Set `CONTAINER_DRIVER_KEEP=1` to keep a failed container, or the partial cluster of a failed create, for inspection. The `unsupported` output of the `run` module lists what the Apple backend dropped.
- **Traefik takes a site down after a change.** Router and service names are global to the daemon; a duplicate across stacks conflicts. Check `docker logs traefik`.
- **Docker Desktop cannot bind port 53 or a host port.** Use `network_mode = "bridge"` on BIND, and publish on `publish_address`. Ports below 1024 need root on macOS: raise `http_port` and `https_port` on Traefik.
- **BGP sessions stay Idle.** Check that the router ID is an address the nodes reach, that `listen_ranges` covers the nodes, that the ASNs mirror each other, and that Cilium's BGP control plane is enabled (`enable_bgp` on k0s, the workload repository on kind).
- **A LoadBalancer address is not routed.** Check the advertisement selector in the Cilium values and the node label `advertise = "bgp"` on the nodes that should advertise.
- **Let's Encrypt validation fails but internal lookups work.** The delegation is wrong or port 53 is not reachable from the internet. Re-run `dig +trace sandbox.example.com SOA` from outside, and check the router forwards. On macOS with Podman, re-create the gvproxy forwards after every machine restart, as the [Podman guide](podman.md) shows.
- **Terraform asks for a variable you did not expect.** A stack reads its own variables: load `.env` with `source .env` in the shell that runs Terraform.
