# OpenBAO

```sh
acme.sh --issue \
  --dns dns_cf \
  -d sandbox.testplay.io \
  -d "*.sandbox.testplay.io" \
  --fullchain-file config/traefik/certs/tls.crt \
  --key-file config/traefik/certs/tls.key
```
