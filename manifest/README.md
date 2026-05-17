# Manifests

```shell
# Create CA issuer secret
kubectl create namespace cert-manager
kubectl -n cert-manager create secret generic ca-issuer-secret --from-literal=token=$CF_DNS_TOKEN

# Create ExternalDNS secret
kubectl -n kube-system create secret generic edns-provider-secret --from-literal=token=$CF_DNS_TOKEN

# Apply repository
kubectl apply -f manifest/repository.yaml

# Apply manifests
kubectl apply -f manifest/envoy.yaml
kubectl apply -f manifest/certmanager.yaml
kubectl apply -f manifest/gateway.yaml
kubectl apply -f manifest/externaldns.yaml
```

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
