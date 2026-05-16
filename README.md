# SandBox

```shell
# Generate openssl config
yq '.config' cert.yaml -o json > pki/openssl.json

# Generate CA and Intermediage CA config
yq '.ca' cert.yaml -o json > pki/ca.json
yq '.intermediate' cert.yaml -o json > pki/intermediate.json

# Generate CA certificate and private key
cfssl genkey -config pki/openssl.json -initca pki/ca.json | cfssljson -bare pki/ca

# Generate Intermediate CA certificate and private key
cfssl gencert \
  -ca pki/ca.pem \
  -ca-key pki/ca-key.pem \
  -config pki/openssl.json \
  -profile intermediate \
  pki/intermediate.json | \
  cfssljson -bare pki/intermediate
```

---

[Auto Install](./autoinstall/README.md)

[VPN Service](./vpn/README.md)

[Kubernetes Cluster](./cluster/README.md)\
[Kubernetes Workload](./manifest/README.md)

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
