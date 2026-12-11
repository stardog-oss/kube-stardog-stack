# Prepared CLI ZIP context, digest-pinned Java and Python runtime inputs.
ARG JAVA_IMAGE
ARG RUNTIME_IMAGE
FROM ${JAVA_IMAGE} AS java
FROM ${RUNTIME_IMAGE}
USER root
ARG CLI_VERSION
ARG IMAGE_VERSION
ARG RUNTIME_IMAGE
ARG JAVA_IMAGE
ENV STARDOG_INSTALL=/opt/stardog \
    STARDOG_HOME=/var/opt/stardog \
    JAVA_HOME=/opt/java/openjdk \
    PATH=/opt/stardog/bin:/opt/java/openjdk/bin:${PATH} \
    SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt \
    PYTHONDONTWRITEBYTECODE=1
LABEL org.opencontainers.image.title="Stardog CLI authentication client" \
      org.opencontainers.image.source="https://github.com/stardog-oss/kube-stardog-stack" \
      org.opencontainers.image.version="${IMAGE_VERSION}" \
      com.stardog.cli.version="${CLI_VERSION}"
COPY --from=java /opt/java/openjdk /opt/java/openjdk
WORKDIR /build
COPY cli/ /opt/stardog/
COPY build.py smoke.py build-info.json ./
COPY stardog_auth/ ./stardog_auth/
RUN python3 -c 'import os,json; d=json.load(open("build-info.json")); assert all(d[k]==os.environ[v] for k,v in (("runtime_image","RUNTIME_IMAGE"),("java_image","JAVA_IMAGE"),("cli_version","CLI_VERSION"),("image_version","IMAGE_VERSION"))), "Build arguments differ from verified inputs"' \
    && python3 build.py /opt/stardog-auth/stardog-auth.pyz \
    && cp smoke.py build-info.json /opt/stardog-auth/ \
    && chmod -R a+rX /opt/stardog /opt/stardog-auth \
    && mkdir -p /var/opt/stardog \
    && chown 100000:100000 /var/opt/stardog \
    && rm -rf /build
USER 100000:100000
WORKDIR /var/opt/stardog
RUN python3 /opt/stardog-auth/smoke.py
# Client only: override the Python base entrypoint, never start a server.
ENTRYPOINT ["python3", "/opt/stardog-auth/stardog-auth.pyz"]
CMD ["--help"]
