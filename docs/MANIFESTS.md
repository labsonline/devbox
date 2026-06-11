# Manifests

Deployment of the actual workloads onto the k0s cluster from
[CLUSTER.md](CLUSTER.md) (export `KUBECONFIG` first). This is the part
of the sandbox that will be converted to a
[k0rdent](https://k0rdent.github.io/docs/) ServiceTemplate — the steps
below validate the flow manually before it is templated. Everything is
applied with `kubectl` from the [manifest/](../manifest/) tree, in the
order below — later steps depend on namespaces, CRDs, and secrets
created by earlier ones. The
OpenBao and Cloudflare values (`INITIAL_ADMIN_PASSWORD`, `VAULT_CACERT`,
`CF_DNS_TOKEN`) come from your environment; see the exported `# MARK:
VAULT` / `# MARK: CLOUDFLARE` sections of [example.env](../example.env).

## Table of contents

- [Namespaces and labels](#namespaces-and-labels)
- [Base manifests](#base-manifests)
- [OpenBao](#openbao)
- [External Secrets](#external-secrets)
- [External DNS](#external-dns)
- [Issuers and gateways](#issuers-and-gateways)
- [MinIO](#minio)
- [Optional — ARP entries](#optional--arp-entries)
- [Roadmap](#roadmap)

## Namespaces and labels

Create the target namespaces and label the ones that receive the
replicated Cloudflare token:

```sh
kubectl create namespace cert-manager
kubectl create namespace operators
kubectl create namespace ucp

kubectl label namespace kube-system cloudflare=token
kubectl label namespace cert-manager cloudflare=token
```

## Base manifests

Register the chart/image repositories, then the Envoy Gateway and
cert-manager stacks:

```sh
kubectl apply -f manifest/repository.yaml
kubectl apply -f manifest/envoy.yaml
kubectl apply -f manifest/certmanager.yaml
```

## OpenBao

> [!NOTE]
> The secrets backend is OpenBao, but it is referred to as Vault
> everywhere: the `vault` CLI (OpenBao is API-compatible), the `VAULT_*`
> environment variables, and the `vault-ca` secret names below.

Authenticate against OpenBao so the AppRole credentials for
External Secrets and cert-manager can be minted in the following steps:

```sh
vault login -method=userpass username=admin password=$INITIAL_ADMIN_PASSWORD -namespace=sandbox
```

The External Secrets store references the AppRole's role ID. If it has
changed, read it back and update `manifest/secret/store.yaml`
accordingly:

```sh
vault read -namespace=sandbox -field=role_id auth/approle/role/externalsecret/role-id
```

## External Secrets

Apply the External Secrets operator, stores, and generators:

```sh
kubectl apply -f manifest/secret
```

## External DNS

```sh
kubectl apply -f manifest/externaldns.yaml
```

## Issuers and gateways

cert-manager and External Secrets each need the Vault CA certificate and
a freshly minted AppRole secret ID:

```sh
# Vault CA certificate and ExternalSecrets AppRole credentials
kubectl -n sre create secret generic vault-ca --from-file ca.crt=$VAULT_CACERT
kubectl -n sre create secret generic external-secrets-vault-credential \
  --from-literal secret-id=$(vault write -f -namespace=sandbox -field=secret_id auth/approle/role/externalsecret/secret-id)

# Vault CA certificate and cert-manager AppRole credentials
kubectl -n cert-manager create secret generic vault-ca --from-file ca.crt=$VAULT_CACERT
kubectl -n cert-manager create secret generic cert-manager-vault-credential \
  --from-literal secret-id=$(vault write -f -namespace=sandbox -field=secret_id auth/approle/role/certmanager/secret-id)
```

> [!WARNING]
> The two secrets below are marked `FIXME` in the source: they hand the
> raw Cloudflare DNS token to the CA issuer and ExternalDNS instead of
> sourcing it through External Secrets. Treat them as interim
> workarounds.

```sh
# FIXME: Create CA issuer secret
kubectl -n cert-manager create secret generic ca-issuer-secret --from-literal=token=$CF_DNS_TOKEN

# FIXME: Create ExternalDNS secret
kubectl -n kube-system create secret generic edns-provider-secret --from-literal=token=$CF_DNS_TOKEN
```

With the secrets in place, apply the issuers and gateways:

```sh
kubectl apply -f manifest/caissuer.yaml
kubectl apply -f manifest/gateway.yaml
```

## MinIO

Create the license and root-credential secrets, then deploy the operator
and tenant:

```sh
kubectl -n operators create secret generic minio-license --from-file=minio.license
kubectl -n ucp create secret generic minio-env-configuration --from-file=config.env=<(cat <<EOL
export MINIO_ROOT_USER=$(uuidgen)
export MINIO_ROOT_PASSWORD=$(openssl rand -hex 16)
EOL
)

kubectl apply -f manifest/ucp/minio
```

> [!IMPORTANT]
> The generated root user and password exist only inside the
> `minio-env-configuration` secret — extract and store them before you
> need to log in.

## Optional — ARP entries

On networks where the LoadBalancer IPs are not advertised (no BGP/L2
announcement), pin them to the node's MAC on your workstation:

```sh
NODE_IP=$(kubectl get node -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')
NODE_MAC=$(ssh admin@$NODE_IP ip link show oam | awk '/ether/{print $2}')
for ip in $(kubectl get svc -A -o jsonpath='{.items[*].status.loadBalancer.ingress[*].ip}'); do
  sudo arp -d "$ip" 2>/dev/null || true
  sudo arp -s "$ip" "$NODE_MAC"
done
```

## Roadmap

- [ ] coder
- [x] externalsecret
- [ ] gatekeeper
- [ ] gitea
- [ ] knative
- [ ] lgtm
- [ ] monitoring
- [ ] msr
- [ ] openbao
- [ ] sonarqube

### Optional

- [x] headscale
- [ ] kubevirt
- [ ] maas
- [ ] netbox
- [ ] openstack
- [ ] rustdesk
