# Stardog CLI authentication framework

This component supplies the SAT-916 provider contract and non-interactive CLI
wrapper. It supports explicit password and token modes. Provider adapters implement
the cloud or identity-provider exchange separately; no provider SDK is bundled here.
Existing Helm Jobs are unchanged. SAT-923 integrates this component with Jobs and
backup CronJobs after their providers are available.

## Run a command

Build the standard-library-only artifact with Python 3.10 or later:

```sh
python3 tools/stardog-auth/build.py /tmp/stardog-auth.pyz
python3 /tmp/stardog-auth.pyz \
  --config /etc/stardog-auth/config.json \
  --tool stardog-admin --server https://stardog.example:5821 \
  --command db backup -- --to "$BACKUP_URL" -- database1
```

The first `--` separates wrapper arguments from downstream arguments. A second
`--`, if needed by Stardog, separates its command options from positional operands.
The wrapper executes an argument array directly, without a shell. It generates:

```text
stardog-admin --server ENDPOINT db backup --token TOKEN --to URL -- database1
```

Use `--command query` for the default Stardog query command, or an explicit group
and subcommand such as `--command query execute` or `--command data add`. Admin
commands require both words, such as `db list`, `role grant`, or `server backup`.
Local commands that do not support authentication, including offline server restore,
should be invoked directly rather than through this wrapper. This is an explicit
command-path interface, not a parser for arbitrary existing CLI command lines.

The wrapper rejects downstream authentication flags, interactive password prompts,
Kerberos mode and server overrides before the positional separator. Use HTTPS with
certificate and hostname verification enabled. Server URLs cannot embed credentials,
queries or fragments. Standard input is closed so unattended Jobs cannot prompt.

## Password configuration

```json
{
  "version": 1,
  "mode": "password",
  "executables": {
    "stardog": "/opt/stardog/bin/stardog",
    "stardog-admin": "/opt/stardog/bin/stardog-admin"
  },
  "password": {
    "username": {"file": "/etc/stardog-credentials/username"},
    "password": {"file": "/etc/stardog-credentials/password"}
  },
  "command_timeout_seconds": 3600
}
```

Mount an existing Kubernetes Secret at those paths. Each credential can instead
use exactly one explicit environment reference, for example
`{"env": "STARDOG_PASSWORD"}`. References contain names or paths, never credential
literals. Files are UTF-8, limited to 64 KiB, and may have one trailing LF or CRLF.
Other whitespace and shell metacharacters are preserved. Both credentials are
required; there is no fallback to Stardog's default administrator credentials.
References are re-read before each command so Secret rotation is observed.

## Token configuration and provider contract

```json
{
  "version": 1,
  "mode": "token",
  "executables": {
    "stardog": "/opt/stardog/bin/stardog",
    "stardog-admin": "/opt/stardog/bin/stardog-admin"
  },
  "provider": {
    "command": ["/opt/stardog-auth/providers/provider-adapter"],
    "timeout_seconds": 30,
    "attempts": 1,
    "settings": {
      "issuer": "https://issuer.example/",
      "audience": "urn:stardog",
      "resource": "provider-specific-resource-if-needed",
      "scopes": ["provider-specific-scope-if-needed"],
      "identity": {"client_id": "application-or-workload-selector"},
      "credential_refs": {"client_secret_file": "/etc/provider/client-secret"}
    }
  },
  "refresh_margin_seconds": 60,
  "command_timeout_seconds": 3600
}
```

`provider-adapter` is a placeholder for an adapter supplied by its provider story,
not an executable shipped by SAT-916. Select only settings applicable to that
provider. The shared runner treats `settings` as an opaque JSON object; the adapter
validates its issuer, audience/resource/scopes, selectors and credential references.
This permits different IdP flows without treating all providers as Entra/MSAL.
Password configuration and token-provider configuration are mutually exclusive.

For each acquisition, the runner starts the configured absolute executable with
its literal argument array. It sends one UTF-8 JSON request on standard input,
then closes that input:

```json
{"version": 1, "settings": {"audience": "urn:stardog"}}
```

The adapter returns exit status zero and exactly one JSON object on stdout:

```json
{"version": 1, "access_token": "opaque-token", "expires_at": 2000000000}
```

`expires_at` is a finite Unix UTC epoch timestamp in seconds, not a relative TTL.
The adapter must calculate it from the actual token response, without inventing a
fallback lifetime. Tokens must be non-empty, contain no whitespace, and be no
larger than 64 KiB. Responses are capped at 1 MiB. Extra fields and incompatible
contract versions are rejected. A token that expires inside the refresh margin is
rejected before a CLI command starts.

Adapters must:

- Acquire an application token without interactive, device-code, user refresh-token,
  developer-login or unintended node-identity fallback.
- Validate their required provider settings before acquisition. Require explicit
  identity selection where multiple identities may be available.
- Read credentials from mounted files or explicitly selected environment references.
  Never accept secret literals in Helm values or write tokens/credentials to disk.
- Keep stdout exclusively for the response. Return nonzero on acquisition failure.
  The wrapper discards provider stderr and never prints the provider response or
  settings, even for malformed responses.
- Package SDK dependencies, trust roots and credential-exchange support at image
  build time. Bound their own HTTP calls within the wrapper's process timeout.

Provider executables and configuration are trusted deployment inputs. Do not put
secrets in provider command arguments or settings. The framework does not inspect
or sandbox adapter code, verify JWT signatures, or prove Stardog compatibility.
Each provider story must test successful and denied real Stardog requests, incorrect
issuer/audience, identity mapping and token expiry.

## Cache, renewal and execution semantics

For multiple commands in one Job, use one Python `Runner` instance. The zipapp
also supports imports through Python's standard zip importer:

```python
import sys
sys.path.insert(0, "/opt/stardog-auth/stardog-auth.pyz")
from stardog_auth import Runner

runner = Runner.from_file("/etc/stardog-auth/config.json")
status = runner.run("stardog-admin", ("db", "list"), server=endpoint)
if status == 0:
    status = runner.run("stardog-admin", ("db", "backup"),
                        ("--to", destination, "--", database), server=endpoint)
```

The runner caches a token only in process memory and renews before subsequent
commands when the refresh margin is reached. A monotonic deadline prevents a
backwards wall-clock change from extending the cached lifetime. A failed renewal
invalidates the cached token and fails closed. Separate wrapper invocations acquire
separate tokens; there is no persistent or shared token cache. A Runner is intended
for sequential use by one workload.

Only acquisition may be retried, with an explicit maximum of three attempts and
0.1–120 seconds per attempt. The default is one attempt. A Stardog command executes
once. Authentication failure, permission denial, interruption, timeout or ambiguous
network failure never triggers automatic replay of a mutating operation.

Tokens are not refreshed inside an already-running CLI process. Set the refresh
margin with the expected command duration in mind, but check the provider's token
lifetime and Stardog's behavior for long operations. A local timeout does not prove
that the server cancelled a request; inspect its outcome before retrying manually.
The command timeout is 1–604800 seconds, with a default of 3600.

The wrapper preserves CLI exit codes. Signal exits use the conventional `128 +
signal` status. Wrapper/configuration/acquisition errors return 125; interruption
returns 130. Provider diagnostics are suppressed. CLI stdout/stderr are streamed
with the active token or password redacted, including matches split across pipe
reads, while retaining other command output needed by discovery callers. This
redaction covers literal credential values, not arbitrary encoded transformations;
adapters must not log them in any form. Callers handling credential-bearing storage
URLs must protect or suppress that output separately.

The Stardog CLI accepts credentials in its process arguments. They are not placed
in shell commands, wrapper diagnostics or files, but same-user process inspection
can still expose them. Run with the workload's restricted OS identity, omit shared
process namespaces, and protect Secret mounts. Do not enable shell tracing around
calls containing separate storage credentials.

## Server trust and storage identity

Client acquisition does not configure Stardog's OAuth trust. Operators must provision
its accepted issuer, audience, signing/JWKS keys, application subject/username mapping,
and least-privilege Stardog roles before using tokens. Application tokens may not
have user claims such as email. See [Stardog OAuth integration](https://docs.stardog.com/operating-stardog/security/oauth-integration).

Storage credentials are independent. A token accepted by Stardog does not itself
grant Azure Blob, S3 or GCP storage access to the server. Password mode, existing SAS
URLs and storage-key configurations remain available. Azure managed/workload
identity, Entra service principals and other IdPs are separate adapters.

## Runtime packaging

The delivery target is **one project-maintained CLI client image**, with modular
provider adapters and explicitly selected authentication flows. Customers download
a prebuilt Docker image archive from GitHub Releases, verify it, then load and push
it into their registry. They do not need to build an image. Separate images per flow
are not planned initially. See [the delivery plan](DELIVERY_PLAN.md) for scope,
release requirements, customer steps and the SAT-916/provider/SAT-923 sequence.

The [client image build](../../images/stardog-cli/README.md) uses the official CLI ZIP
with Java and Python runtimes for remote operations. Provider SDK dependencies
will be added and locked with their adapters; offline native server restore is not
part of that image.
The Dockerfile below is an interim packaging check against a full Stardog base;
it is retained for development compatibility. The client-only image build now lives
under `images/stardog-cli/`; release publication and real provider adapters are pending.


The wrapper requires Unix, Python >=3.10 with its standard library, and the target
Stardog CLI executables. No Python packages or internet access are needed to build
the zipapp. The consumer image must also contain a JRE and the CLI's native/runtime
dependencies, a writable temporary directory, and system CA roots. Provider adapters
add their own locked dependencies; never install them at Job startup.

The supplied Dockerfile layers the deterministic zipapp onto an existing approved
Stardog-plus-Python runtime image. Both image inputs must be digest-pinned:

```sh
docker build -f tools/stardog-auth/Dockerfile tools/stardog-auth \
  --build-arg PYTHON_BUILD_IMAGE="$APPROVED_PYTHON_IMAGE_WITH_DIGEST" \
  --build-arg STARDOG_RUNTIME_IMAGE="$APPROVED_STARDOG_PYTHON_IMAGE_WITH_DIGEST" \
  -t stardog-auth:local
```

Stardog images that already include Python >=3.10 can be used as the runtime base;
verify the specific image version. Lock the Python/provider dependency versions in
the consuming image. The Dockerfile sets `SSL_CERT_FILE` to `/etc/ssl/certs/ca-certificates.crt`
(overridable with the `CA_BUNDLE_PATH` build argument) and verifies that Python
loads CA roots. It checks Python and both CLI paths, then runs as UID/GID
100000. It preserves the runtime base's entrypoint; Jobs invoke `python3
/opt/stardog-auth/stardog-auth.pyz` explicitly. Each included provider adapter must additionally
pass its self-check and real integration checks before the common image is released. SAT-923 selects
the consumer image and Kubernetes service accounts, labels and mounts.

CA and proxy settings belong to the provider SDK and Stardog JVM respectively.
Use mounted public CA files and provider-supported proxy settings; do not disable
certificate verification or assume Python's trust store configures the Java CLI.
No token volume is needed for this in-process design. Any future cross-container
exchange must use a memory-backed volume with restrictive permissions, never a PVC.

## Development checks

```sh
python3 -m unittest discover -s tools/stardog-auth/tests -v
```

Contract tests use disposable fake providers and CLI processes. They cover argument
placement, literal argument preservation, cache/renewal, sanitized failure paths,
timeouts, denied-command exit status, password references and deterministic packaging.
Provider stories add real token-exchange and Stardog compatibility tests. CI runs
the framework checks separately from Helm validation.
