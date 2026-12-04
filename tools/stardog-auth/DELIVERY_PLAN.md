# CLI authentication delivery plan

## Agreed design

Deliver one maintained CLI client image containing the Stardog CLI, shared
SAT-916 authentication framework, and the provider adapters supported by that
release. Customers select an authentication flow explicitly. Each adapter owns
its configuration validation and token exchange; the shared runner owns token
expiry, command execution and sanitized error handling. There is no automatic
fallback between flows, developer credentials or node identities.

Keep password authentication available. Authentication to Stardog is independent
of Azure Blob SAS, S3 IAM/key and GCP storage authentication. Identity support adds
an option rather than replacing existing credentials.

Start with Entra support and add other adapters through their provider stories.
Do not produce a separate image for every flow initially. Keep dependency sets and
build inputs modular so smaller variants can be produced later if justified.

## Work sequence and ownership

1. **SAT-916, shared framework and packaging foundation.** Complete the versioned
   provider contract, password/token modes, in-memory renewal, CLI execution,
   safe diagnostics, contract tests and reusable build inputs. Keep cloud SDKs out
   of the runner. The Dockerfile in `tools/stardog-auth/` is an interim full-Stardog-base
   packaging check. `images/stardog-cli/` now supplies the client-only ZIP build,
   archive export and automatic PR CI validation; release publication remains gated.
2. **Provider stories.** SAT-595 adds Entra service-principal secret/certificate
   flows; SAT-659 adds Azure managed identity and AKS Workload Identity. They share
   the provider contract but remain distinct explicit flows. Each story supplies
   locked dependencies, adapter-specific validation, image self-checks and real
   successful/denied Stardog integration tests. Additional IdPs follow through
   their existing stories, subject to compatibility confirmation.
3. **CLI image release pipeline.** Build and validate the common client image
   from the official versioned CLI ZIP. Publish a prebuilt image archive and
   verification material as assets of a versioned GitHub Release. Customers must
   not need to run a Docker build. Development Actions artifacts may supplement
   releases but are not the customer distribution channel. Record this packaging
   work in SAT-916 and coordinate release completion with the first usable adapter.
4. **SAT-923, Helm integration.** Add an explicit client image repository/tag or
   digest override for Jobs, separate from the server image. Wire the chosen auth
   flow, service account, pod labels, credential/projected-token mounts and runtime
   configuration into server/database backup Jobs and applicable lifecycle Jobs.
   Preserve existing password defaults and Azure CSI behavior. Integrate the
   database runner after SAT-715's interface settles; reconcile server-backup
   template changes with PR #29 before merging overlapping integration changes.

The framework and provider work can start from main without waiting for all
backup/restore PRs. Keep the SAT-913 worktree intact. Do not base the identity
framework on PR #29's unresolved restore changes.

## Client image and release requirements

- Use the official CLI ZIP with an explicit version and verified checksum.
  Confirm that it includes both CLI tools and the native/runtime libraries needed
  by the commands we support. Use a compatible Java runtime and Python >=3.10.
- Include the framework and supported adapters in the image at build time. Lock
  base image digests and Python/provider dependencies. Do not download packages or
  code when a CronJob starts, and do not rely on Helm to install SDKs.
- Provide CA roots for Python/provider HTTP calls and the Java CLI independently.
  Retain certificate and hostname verification, non-root execution, writable
  ephemeral temporary space and runtime Secret mounts. Include no credentials,
  license keys or token caches in release layers or archives.
- Test CLI version/help, wrapper import, CA trust, each included adapter's contract,
  password compatibility and representative real backup requests. Verify native
  command support before claiming parity with the full server image.
- Identify the CLI version and framework/image release version separately. Record
  included SDK versions and tested Stardog server compatibility. Avoid mutable
  `latest` in production examples.
- Publish compressed Docker image archives that work with `docker load`, named
  with release version and supported architecture. Start only with architectures
  supported by the CLI ZIP; do not promise arm64 before validating native libs.
- Attach SHA-256 checksums, an SBOM and signed build provenance/verification
  instructions. Scan and rebuild releases when dependency security fixes require it.
- Keep publication gated to approved release workflows. Verify access to the
  official CLI distribution and its intended release distribution channel before
  enabling public uploads. Do not publish anything as part of this plan update.

## Customer workflow

1. Download the prebuilt archive for the required release and architecture.
2. Verify its checksum and provenance.
3. Load the image using `docker load`, retag it, and push it to the customer's
   container registry. This copies a prebuilt image; it does not rebuild one.
4. Configure Helm's Job client image to reference that registry, preferably by
   digest, and explicitly select the desired authentication flow.
5. Configure runtime identity bindings or credential Secrets and Stardog's issuer,
   audience, signing/JWKS, subject mapping and role prerequisites.

The Stardog server image stays independently configured. A custom customer image
remains possible, but it is not required for supported authentication flows.

## Completion checks

The plan is delivered when customers can download, verify, load and mirror an image,
select it in Helm, and run a permitted backup using a supported identity flow while
unauthorized operations fail. CI must also verify token renewal failures, missing or
conflicting configuration, no cross-flow fallback, no secret output and preservation
of existing password-based backup behavior. Contract tests alone do not establish
real provider/Stardog compatibility.
