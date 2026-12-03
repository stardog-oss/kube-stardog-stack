#!/usr/bin/env bash
{ set +x; } 2>/dev/null
set -euo pipefail
trust=/etc/stardog-backup-trust/trust.p12
ca=/etc/stardog-backup-ca/ca.pem
test -s "$ca" || { echo "Backup CA/certificate bundle is empty." >&2; exit 1; }
source_store=""
for candidate in "${JAVA_HOME:-/usr}/lib/security/cacerts" /etc/ssl/certs/java/cacerts; do
  if [[ -f "$candidate" ]]; then source_store=$candidate; break; fi
done
if [[ -z "$source_store" ]]; then
  echo "Cannot find JVM default trust store for backup client." >&2
  exit 1
fi
# This store contains public certificates only. Its fixed password is not a credential.
keytool -importkeystore -srckeystore "$source_store" -srcstorepass:env SOURCE_PASS \
  -destkeystore "$trust" -deststoretype PKCS12 -deststorepass changeit -noprompt >/dev/null 2>&1
cert_dir=$(mktemp -d)
trap 'rm -rf "$cert_dir"' EXIT
awk '/-----BEGIN CERTIFICATE-----/ {n++; f=sprintf("%s/cert-%d.pem", d, n)} f {print > f} /-----END CERTIFICATE-----/ {f=""}' d="$cert_dir" "$ca"
count=0
for cert in "$cert_dir"/cert-*.pem; do
  [[ -s "$cert" ]] || continue
  keytool -importcert -alias "backup-$(basename "$cert")" -file "$cert" \
    -keystore "$trust" -storepass changeit -noprompt >/dev/null 2>&1
  count=$((count+1))
done
if [[ $count -eq 0 ]]; then echo "No certificates found for backup trust." >&2; exit 1; fi
echo "Backup client trust store prepared."
