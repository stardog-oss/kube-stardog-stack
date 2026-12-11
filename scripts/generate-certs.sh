#!/usr/bin/env bash
set -euo pipefail
umask 077
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Keep generated material outside the tracked scripts directory, regardless of cwd.
# /cert/ is excluded by the repository's .gitignore.
mkdir -p "${script_dir}/../cert"
cd "${script_dir}/../cert"
printf 'Certificate output directory: %s\n' "$PWD"

# Create missing OpenSSL configurations in the ignored output directory.
if [[ ! -f ca.cnf ]]; then
  cat > ca.cnf <<'CA_CONFIG'
[req]
prompt = no
distinguished_name = dn
x509_extensions = v3_ca
[dn]
CN = Stardog CMC Internal Root CA
O = Stardog CMC
[v3_ca]
basicConstraints = critical,CA:true,pathlen:0
keyUsage = critical,keyCertSign,cRLSign
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always,issuer
CA_CONFIG
fi

if [[ ! -f server.cnf ]]; then
  cat > server.cnf <<'SERVER_CONFIG'
[req]
prompt = no
distinguished_name = dn
req_extensions = v3_server
[dn]
CN = stardog-sd-stack.stardog.svc.cluster.local
O = Stardog CMC
[v3_server]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature,keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = @names
[names]
DNS.1 = stardog-sd-stack
DNS.2 = stardog-sd-stack.stardog
DNS.3 = stardog-sd-stack.stardog.svc
DNS.4 = stardog-sd-stack.stardog.svc.cluster.local
DNS.5 = stardog-sd-stack-headless
DNS.6 = stardog-sd-stack-headless.stardog.svc.cluster.local
DNS.7 = stardog-sd-stack-0.stardog-sd-stack-headless.stardog.svc.cluster.local
DNS.8 = stardog-sd-stack-1.stardog-sd-stack-headless.stardog.svc.cluster.local
DNS.9 = sparql.cmc.training.sd-testlab.com
DNS.10 = localhost
IP.1 = 127.0.0.1
SERVER_CONFIG
fi

# Preserve existing keys and certificates; resume a failed CA creation.
if [[ -e ca.crt && ! -s ca.key ]]; then
  echo 'CA certificate exists without its private key; restore the key before continuing.' >&2
  exit 1
fi
if [[ ! -s ca.key ]]; then
  openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:3072 -out ca.key
fi
openssl pkey -in ca.key -check -noout >/dev/null
if [[ ! -s ca.crt ]]; then
  openssl req -x509 -new -sha256 -days 3650 -key ca.key -out ca.crt -config ca.cnf
fi
ca_cert_pub=$(openssl x509 -in ca.crt -pubkey -noout | openssl pkey -pubin -outform DER | openssl dgst -sha256)
ca_key_pub=$(openssl pkey -in ca.key -pubout -outform DER | openssl dgst -sha256)
[[ "$ca_cert_pub" = "$ca_key_pub" ]] || { echo 'CA key does not match the CA certificate.' >&2; exit 1; }
if [[ -e tls.key || -e tls.crt || -e server.crt ]]; then
  [[ -s tls.key && -s tls.crt && -s server.crt ]] || { echo 'Incomplete server certificate set; restore the missing file before continuing.' >&2; exit 1; }
else
  openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:3072 -out tls.key
  openssl req -new -sha256 -key tls.key -out server.csr -config server.cnf
  openssl x509 -req -sha256 -days 365 -in server.csr -CA ca.crt -CAkey ca.key \
    -CAcreateserial -out server.crt -extfile server.cnf -extensions v3_server
  cat server.crt ca.crt > tls.crt
fi
chmod 600 ca.key tls.key
openssl verify -purpose sslserver -CAfile ca.crt server.crt
openssl x509 -in server.crt -noout -checkend 86400
cert_pub=$(openssl x509 -in server.crt -pubkey -noout | openssl pkey -pubin -outform DER | openssl dgst -sha256)
key_pub=$(openssl pkey -in tls.key -pubout -outform DER | openssl dgst -sha256)
[[ "$cert_pub" = "$key_pub" ]] || { echo 'Server key does not match the certificate.' >&2; exit 1; }
openssl x509 -in server.crt -noout -subject -issuer -dates -ext subjectAltName
