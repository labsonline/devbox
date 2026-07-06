# OpenBAO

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
