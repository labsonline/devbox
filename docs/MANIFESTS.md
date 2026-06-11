# Manifests

```shell
kubectl create namespace cert-manager
kubectl create namespace operators
kubectl create namespace ucp

kubectl label namespace kube-system cloudflare=token
kubectl label namespace cert-manager cloudflare=token

# Apply repository
kubectl apply -f manifest/repository.yaml

# Apply manifests
kubectl apply -f manifest/envoy.yaml
kubectl apply -f manifest/certmanager.yaml

# MARK: Vault

# TODO: openbao

# Authenticate with Vault and create secrets for ExternalSecrets
vault login -method=userpass username=admin password=$INITIAL_ADMIN_PASSWORD -namespace=sandbox

# Retrieve the role ID and secret ID for the ExternalSecrets AppRole (update manifest/secret/store.yaml with the correct role ID)
# vault read -namespace=sandbox -field=role_id auth/approle/role/externalsecret/role-id

# MARK: External Secret

# Add secrets
kubectl apply -f manifest/secret

# MARK: External DNS

# Apply manifests
kubectl apply -f manifest/externaldns.yaml

# MARK: Issuers & Gateways

# Create Kubernetes secrets for Vault CA certificate and ExternalSecrets AppRole credentials
kubectl -n sre create secret generic vault-ca --from-file ca.crt=$VAULT_CACERT
kubectl -n sre create secret generic external-secrets-vault-credential \
  --from-literal secret-id=$(vault write -f -namespace=sandbox -field=secret_id auth/approle/role/externalsecret/secret-id)

# Create Kubernetes secrets for Vault CA certificate and cert-manager AppRole credentials
kubectl -n cert-manager create secret generic vault-ca --from-file ca.crt=$VAULT_CACERT
kubectl -n cert-manager create secret generic cert-manager-vault-credential \
  --from-literal secret-id=$(vault write -f -namespace=sandbox -field=secret_id auth/approle/role/certmanager/secret-id)

# FIXME: Create CA issuer secret
kubectl -n cert-manager create secret generic ca-issuer-secret --from-literal=token=$CF_DNS_TOKEN

# FIXME: Create ExternalDNS secret
kubectl -n kube-system create secret generic edns-provider-secret --from-literal=token=$CF_DNS_TOKEN

# Apply remaining manifests
kubectl apply -f manifest/caissuer.yaml
kubectl apply -f manifest/gateway.yaml

# MARK: MinIO

# Create MinIO license and environment configuration secrets
kubectl -n operators create secret generic minio-license --from-file=minio.license
kubectl -n ucp create secret generic minio-env-configuration --from-file=config.env=<(cat <<EOL
export MINIO_ROOT_USER=$(uuidgen)
export MINIO_ROOT_PASSWORD=$(openssl rand -hex 16)
EOL
)

# Apply MinIO manifest
kubectl apply -f manifest/ucp/minio

# MARK: Optional

# Add ARP entries for each load balancer IP
# NODE_IP=$(kubectl get node -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')
# NODE_MAC=$(ssh admin@$NODE_IP ip link show oam | awk '/ether/{print $2}')
# for ip in $(kubectl get svc -A -o jsonpath='{.items[*].status.loadBalancer.ingress[*].ip}'); do
#   sudo arp -d "$ip" 2>/dev/null || true
#   sudo arp -s "$ip" "$NODE_MAC"
# done
```

---

## Todos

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

---

Copyright (c) 2026 Schubert Anselme <schubert@anselm.es>

This program is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

This program is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with this program. If not, see <https://www.gnu.org/licenses/>.
