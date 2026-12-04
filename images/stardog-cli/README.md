# Stardog CLI client image

Build a client-only image from the official [Stardog CLI ZIP](https://docs.stardog.com/install-stardog/client/install-from-zip),
a digest-pinned Python runtime and a digest-pinned Java runtime. It includes both
CLI tools and the shared authentication wrapper. It does not contain a Stardog
server and does not start one. No credentials or license are built into the image.

The current image contains **no real identity-provider adapters yet**. This is the
SAT-916 packaging foundation. Password mode and fake-provider contract tests work;
managed identity/service-principal support is added and validated by their provider
stories. The agreed delivery target is one maintained image containing the adapters
supported in that release, with explicit selection and no fallback between flows.

## Build and validate locally

Maintainers supply a reviewed CLI ZIP checksum and exact version, plus digest-pinned
compatible runtime images. The CLI launcher paths are validated before extraction,
and both executables must report the expected version inside the image.

```sh
python3 images/stardog-cli/build.py \
  --archive /path/to/stardog-cli.zip \
  --sha256 "$REVIEWED_CLI_SHA256" \
  --cli-version "$CLI_VERSION" \
  --image-version "$IMAGE_VERSION" \
  --runtime-image "$PYTHON_IMAGE_WITH_DIGEST" \
  --java-image "$JAVA_IMAGE_WITH_DIGEST" \
  --architecture amd64 \
  --output /tmp/stardog-cli-image-artifacts
```

The tested runtime family is Python slim Bookworm plus Temurin 21 JRE Jammy; the
Java runtime is copied from its image into Python's image. Base digests are explicit
inputs rather than mutable defaults. Choose the Java version compatible with the
CLI release, and validate the combination again when either base changes. The CLI
ZIP's Linux launchers require bash, which this runtime family includes. Provider
stories add locked SDK dependencies at image build time; Jobs install nothing.

The vendor documentation links a `latest` ZIP. Pinning that URL's expected checksum
and version makes a changed download fail closed; it does not make the URL immutable
or guarantee the old ZIP remains available. Preserve approved source archives in the
maintainer's artifact store or use a version-specific vendor URL when available.
Record the checksum from a trusted source and review it before a release; an observed
download checksum is an integrity pin, not a publisher signature.

`prepare.py` accepts the CLI ZIP layout with one installation root, including
`bin/stardog` and `bin/stardog-admin`. It verifies the checksum before extraction,
rejects traversal, links, special files, duplicate file paths, unexpected server
payloads and oversized extraction. The supplied ZIP is a maintainer-trusted build
input. `build.py` never overwrites existing artifact directories.

Build steps have networking disabled after bases are obtained. Smoke checks run
without network access as UID/GID 100000 and repeat with a read-only filesystem,
no capabilities and writable temporary/home tmpfs mounts. They check Java, Python,
CA roots, both CLI versions and backup/list help. These offline checks are not proof
of a successful remote backup or provider exchange.

The CLI-only package excludes server native libraries. Offline server restore and
other native/server operations are not claimed to work in this image. Keep those
operations on an appropriate server image. Helm backup integration and its image
selection will be delivered under SAT-923; existing Jobs are unchanged here.

## Generated artifacts

The build creates:

- `stardog-cli-auth-<image-version>-cli<cli-version>-amd64.tar.gz`: a compressed
  `docker image save` archive with image configuration, layers and tag.
- `SHA256SUMS`: the archive's SHA-256 checksum.
- `build-info.json`: source checksum, CLI/image versions, base refs, architecture,
  local image ID, included providers and `release_ready: false`.

To validate the customer transfer locally:

```sh
cd /tmp/stardog-cli-image-artifacts
sha256sum --check SHA256SUMS
docker load --input stardog-cli-auth-<image-version>-cli<cli-version>-amd64.tar.gz
docker tag stardog-cli-auth:<image-version>-cli<cli-version>-amd64 \
  customer.registry/stardog-cli-auth:<image-version>-cli<cli-version>
docker push customer.registry/stardog-cli-auth:<image-version>-cli<cli-version>
```

The customer loads and mirrors an existing image; no Docker build is required.
Helm will reference their registry and optionally an image digest. Do not use
`docker import`, which does not preserve the image configuration from `docker save`.

## CI and publication boundary

`cli-auth.yml` runs framework and archive-input unit tests. The
`cli-client-image.yml` workflow also runs automatically for PR changes to this
image, framework or workflow, and for corresponding pushes to main. It reads
[build-inputs.json](build-inputs.json) for the reviewed CLI version, ZIP checksum,
image version and base digests, builds and smoke-tests an amd64 image, then uploads
the versioned archive, checksum and build metadata as a short-lived **validation**
Actions artifact. A changed latest ZIP fails its pinned checksum rather than
silently changing the CLI version. Updating the reviewed pins requires a code change.

Manual dispatch remains available: blank inputs use the reviewed pins, while
non-empty overrides are validated before download and build. Artifact names include
the effective CLI and image versions. The workflow uses read-only repository
permissions, does not push images and does not publish GitHub Releases.

The future customer channel is a versioned **GitHub Release asset**, not these
expiring CI artifacts. Release publication remains gated until provider integration,
SDK dependency locking, SBOM generation, vulnerability policy, signed provenance
and the source distribution channel are validated. Add archive load/round-trip and
real permitted/denied backup tests to that release gate. Supply architecture-specific
archives only for combinations we actually validate. No arm64 release is claimed by
this initial amd64 workflow.

See [the delivery plan](../../tools/stardog-auth/DELIVERY_PLAN.md) for ticket boundaries.
