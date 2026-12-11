# Supply approved digest-pinned images explicitly. The runtime base must contain
# Stardog CLI, Python >=3.10, system CA roots and the provider's locked dependencies.
ARG PYTHON_BUILD_IMAGE
ARG STARDOG_RUNTIME_IMAGE
FROM ${PYTHON_BUILD_IMAGE} AS build
USER root
ARG PYTHON_BUILD_IMAGE
ARG STARDOG_RUNTIME_IMAGE
WORKDIR /src
COPY build.py ./
COPY stardog_auth ./stardog_auth
RUN python3 -c 'import os,re; assert all(re.fullmatch(r".+@sha256:[0-9a-f]{64}",os.environ[k]) for k in ("PYTHON_BUILD_IMAGE","STARDOG_RUNTIME_IMAGE")), "Both image arguments must be digest-pinned"'
RUN python3 build.py /out/stardog-auth.pyz

FROM ${STARDOG_RUNTIME_IMAGE}
USER root
ARG CA_BUNDLE_PATH=/etc/ssl/certs/ca-certificates.crt
ENV SSL_CERT_FILE=${CA_BUNDLE_PATH}
COPY --from=build --chmod=0555 /out/stardog-auth.pyz /opt/stardog-auth/stardog-auth.pyz
RUN python3 -c 'import sys,ssl,selectors,subprocess; assert sys.version_info >= (3,10); assert ssl.create_default_context().get_ca_certs(), "Configure a readable system CA bundle"' \
    && test -x /opt/stardog/bin/stardog \
    && test -x /opt/stardog/bin/stardog-admin \
    && python3 /opt/stardog-auth/stardog-auth.pyz --help >/dev/null
USER 100000:100000
# Preserve the Stardog base image's entrypoint. Jobs invoke the wrapper explicitly.
