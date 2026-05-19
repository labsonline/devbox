# Manifests

```shell
kubectl create namespace cert-manager
kubectl create namespace operators
kubectl create namespace ucp

# Create CA issuer secret
kubectl -n cert-manager create secret generic ca-issuer-secret --from-literal=token=$CF_DNS_TOKEN

# Create ExternalDNS secret
kubectl -n kube-system create secret generic edns-provider-secret --from-literal=token=$CF_DNS_TOKEN

# Apply repository
kubectl apply -f manifest/repository.yaml

# Apply manifests
kubectl apply -f manifest/envoy.yaml
kubectl apply -f manifest/certmanager.yaml
kubectl apply -f manifest/externaldns.yaml

# Create MinIO license and environment configuration secrets
kubectl -n operators create secret generic minio-license --from-file=minio.license
kubectl -n ucp create secret generic minio-env-configuration --from-file=config.env=<(cat <<EOL
export MINIO_ROOT_USER=$(uuidgen)
export MINIO_ROOT_PASSWORD=$(openssl rand -hex 16)
EOL
)

# Apply MinIO manifest
kubectl apply -f manifest/ucp/minio

# Apply remaining manifests
kubectl apply -f manifest/caissuer.yaml
kubectl apply -f manifest/gateway.yaml

# Add ARP entries for each load balancer IP
NODE_IP=$(kubectl get node -o jsonpath='{.items[0].status.addresses[?(@.type=="InternalIP")].address}')
NODE_MAC=$(ssh admin@$NODE_IP ip link show oam | awk '/ether/{print $2}')
for ip in $(kubectl get svc -A -o jsonpath='{.items[*].status.loadBalancer.ingress[*].ip}'); do
  sudo arp -d "$ip" 2>/dev/null || true
  sudo arp -s "$ip" "$NODE_MAC"
done
```

---

## Todos

- [ ] coder
- [ ] externalsecret
- [ ] gatekeeper
- [ ] gitea
- [ ] knative
- [ ] lgtm
- [ ] monitoring
- [ ] msr
- [ ] openbao
- [ ] sonarqube

### Optional

- [ ] headscale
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
