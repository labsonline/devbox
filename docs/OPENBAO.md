# OpenBAO

## Config

`openbao.hcl` is rendered on the host from `openbao.hcl.tmpl`
(gitignored, like `config/bind` and `config/frr`):

```sh
cp config/openbao/openbao.example.env config/openbao/openbao.env   # edit pins/password
set -a; source config/openbao/openbao.env; set +a
envsubst '${DOMAIN_NAME}' <config/openbao/openbao.hcl.tmpl >config/openbao/openbao.hcl
```

## Backend certificate (cfssl)

Traefik terminates public TLS with the wildcard cert in
`config/traefik/certs`; this cert only secures the traefik→openbao hop
and openbao's own listener.

```sh
cfssl gencert \
  -ca pki/intermediate.pem \
  -ca-key pki/intermediate-key.pem \
  -config pki/openssl.json \
  -profile server pki/openbao.json | cfssljson -bare pki/openbao

cp pki/openbao/openbao.pem config/openbao/certs/tls.crt
cp pki/openbao/openbao-key.pem config/openbao/certs/tls.key

cat pki/intermediate-full.pem >>config/openbao/certs/tls.crt
```
