# Stardog TLS 

Run commands from the repository root. This configuration targets Kubernetes
context `sdtraining-kubernetes`, namespace `stardog`, release `sd-stack`.


The server certificate is signed by a private CA created for this environment.
The existing public Gateway certificates remain managed by cert-manager.
Stardog HTTPS is exposed internally on Service port **5821**. HTTP **5820**
remains enabled because the existing Gateway backend, health checks, and backup
jobs use it. This does not configure TLS between the Gateway and Stardog.
Clients connecting directly to Stardog HTTPS must trust `cert/ca.crt`.

## Generate the CA and server certificates

OpenSSL is required. The script contains the exact `openssl genpkey`,
`openssl req`, and `openssl x509` commands used to issue the certificates:

```bash
bash scripts/generate-certs.sh
```

The script creates the following files inside the repository-root `cert/`
directory, regardless of the directory from which you invoke it:

- `ca.key`, `ca.crt`: private CA key and certificate, valid for 10 years.
- `tls.key`: server private key.
- `server.csr`, `server.crt`: server request and certificate, valid for 365 days.
- `tls.crt`: server certificate followed by the CA certificate chain.
- `ca.srl`: CA signing serial number.

The CA constraints are in `cert/ca.cnf`; the server names and extensions are
in `cert/server.cnf`. The SANs cover `stardog-sd-stack` in namespace `stardog`,
the Service's full `cluster.local` name, both source pod DNS names, the headless
Service, `sparql.training.sd-testlab.com`, `localhost`, and `127.0.0.1`.

Rerunning the script verifies existing files instead of replacing them.
Private keys have mode `0600`. Keep the CA private key outside the cluster;
only the server key is uploaded. The repository's `.gitignore` excludes the
entire `cert/` directory, including both private keys. Explicit ignore rules
also protect `scripts/ca.key` and `scripts/tls.key` left by older script versions.
Ignore rules do not untrack files that were already committed; check
`git ls-files cert/ scripts/ca.key scripts/tls.key` before staging changes.

Verify the certificate chain and inspect the names:

```bash
openssl verify -purpose sslserver \
  -CAfile cert/ca.crt \
  cert/server.crt
openssl x509 -in cert/server.crt \
  -noout -subject -issuer -dates -ext subjectAltName
```

## Create the Kubernetes Secrets

Check the context before applying:

```bash
kubectl config current-context
# Expected: sdtraining-kubernetes

kubectl create secret tls stardog-server-tls \
  --namespace stardog \
  --cert=cert/tls.crt \
  --key=cert/tls.key \
  --dry-run=client -o yaml | kubectl apply -f -

kubectl create secret generic stardog-ca-bundle \
  --namespace stardog \
  --from-file=ca.crt=cert/ca.crt \
  --dry-run=client -o yaml | kubectl apply -f -
```

The CA Secret key must be exactly `ca.crt`. No local filesystem path belongs
in the Secret key name.

Save the complete intended configuration for the existing release as
`release-values.yaml`. Start from the values used to deploy that release,
including its image, storage, cluster, Gateway, and credential Secret settings.
Merge the following TLS settings into the existing `stardog:` map in that file,
preserving any other TLS settings. Do not replace the complete release
configuration with this snippet or add a duplicate `stardog:` key:

```yaml
stardog:
  tls:
    sparql:
      enabled: true
      required: false
      secretName: stardog-server-tls
    keystore:
      create: true
    truststore:
      enabled: true
      name: stardog-truststore.p12
      type: PKCS12
      caSecretName: stardog-ca-bundle
      caSecretKey: ca.crt
```

The chart generates the server PKCS12 keystore from the TLS Secret, and builds
the truststore from the JVM's standard CAs plus the private CA. No manual JKS
or PKCS12 conversion is needed.

## Deploy

Use the `release-values.yaml` file prepared above. The repository's default
`values.yaml` does not enable Stardog TLS; passing it alone does not apply the
TLS settings shown in this guide.

For this existing release, admin and backup credentials are already initialized.
Skip the initialization hook, which otherwise fails on an existing backup role
permission. Keep hooks enabled on a new installation that needs credential setup.

```bash
helm upgrade --install sd-stack . \
  --namespace stardog \
  --values release-values.yaml \
  --no-hooks --wait --timeout 30m

kubectl rollout status statefulset/stardog-sd-stack \
  --namespace stardog --timeout=15m
kubectl get service stardog-sd-stack --namespace stardog
```

The Service should expose `5820/TCP` and `5821/TCP`.

## Verify HTTPS with certificate validation

From each server pod, validate the TLS health endpoint using the mounted
certificate chain, which includes the private CA:

```bash
for pod in stardog-sd-stack-0 stardog-sd-stack-1; do
  kubectl exec --namespace stardog "$pod" --container stardog-sd-stack -- \
    curl --fail --silent --show-error --head \
    --cacert /var/opt/stardog/ssl/tls.crt \
    https://localhost:5821/admin/healthcheck
done
```

For a local client, run this in one terminal:

```bash
kubectl port-forward --namespace stardog service/stardog-sd-stack 15821:5821
```

Then verify in another terminal from the repository root:

```bash
curl --fail --head \
  --cacert cert/ca.crt \
  https://localhost:15821/admin/healthcheck
```

These checks validate the certificate and hostname; they do not use `-k`.
When renewing the server certificate, keep the existing CA, sign a new leaf
certificate with matching SANs, update `stardog-server-tls`, and restart the
Stardog StatefulSet so the startup hook rebuilds the PKCS12 keystore.

The startup truststore helper uses a temporary directory inside its writable
keystore volume, so importing this CA works with a read-only root filesystem.
This deployment includes the corresponding fix in
`charts/stardog/files/pre-hook-script.sh`.
