# Changelog

## Unreleased
- Support fully qualified Stardog image repositories with `image.repositoryIncludesRegistry`.

## 4.4.0
- Support independent existing Secrets for backup storage credentials: AWS S3
  preserves `bucketName`/`region`/`accessKey`/`secretKey`, while Azure
  preserves `accountname`/`accountkey`; mutually exclusive plain-value
  compatibility options remain available.
- Add a structured backup and restore guide organized by existing PVC, Amazon
  S3, and Azure Storage Account destinations, with complete setup,
  verification, restore, validation, and troubleshooting steps.
- Decouple restore storage from backup configuration: S3 restores can create a
  restore-only credential Secret, and Azure restores can provision a dedicated
  Blob CSI PV/PVC and Secret without enabling backup or reusing its PVC.
- Add a complete step-by-step backup and restore runbook for S3, Azure Blob,
  and generic PVC storage, including verification, destructive recovery,
  ZooKeeper reset, monitoring, validation, and exit procedures.
- Add guarded, opt-in initialization of empty Stardog data PVCs from an explicit
  server backup on an existing PVC.
- Require a pinned Stardog image, restore identifier, backup ID, safe relative
  backup path, and explicit empty-volume acknowledgement in restore mode.
- Make restore retries idempotent with per-PVC completion markers and prevent
  the normal post-install job from changing restored credentials.
- Add `backup.cronjob.suspend` and a restore operations guide.
- Write non-secret, copy-ready Helm restore values beside each successful Azure
  or PersistentVolume backup, including its ID, path, PVC, image tag, and safety
  settings.
- Report the configured storage backend and non-secret destination details in
  backup Job logs, including Azure account/container, S3 bucket/region/prefix,
  or the PersistentVolumeClaim and mounted path.
- Accept the legacy `backup.location.aws` S3 configuration and fail chart
  rendering when a backup CronJob has zero or multiple storage backends,
  preventing no-op Jobs from being reported as successful backups.
- Omit the S3 `LocationConstraint` when the configured region is `us-east-1`,
  matching AWS's special bucket-creation requirement.
- Support guarded initialization of empty Stardog data PVCs directly from an
  S3 server backup using an explicit backup ID, node ID, bucket, prefix, region,
  and Secret-based AWS credentials.
- Upload versioned and `latest` non-secret restore values beside every
  successful S3 backup, including the exact backup ID and discovered Stardog
  node ID needed for a restore.
- SAT-913: add S3 database backups using the shared schedules and runner, Secret-backed URLs with encoded key pairs or server instance-role authentication, S3-compatible endpoint validation, and S3 replication guards. Preserve Azure database and existing server backups.
- Protect normal server initialization with a recovery-aware startup probe; include the configured per-endpoint ZooKeeper wait in the HA startup budget before enabling liveness checks.
- SAT-895: add a fixed startup wrapper with per-pod modes selected through a ConfigMap and applied on pod restart; default to normal startup and support shell or isolated Stardog safe mode with recovery-aware probes.
- Preserve default file-based server-backup replication while rejecting HTTP/HTTPS replication for Azure database backups; reject duplicate databases per schedule, and honor required SPARQL TLS with SSL Service exposure and verified JVM certificate trust in backup pods.
- SAT-715: add independent Azure Blob URL database backups under `databaseBackup.*`, with multiple schedules, per-schedule database lists or discovery, existing Secret credentials, and a shared runner for future S3/GCP support. Preserve existing server backups and Azure CSI resources.
- Give each database backup pod its own destination prefix so repeated Azure backups and retries do not collide with existing blobs. Validate Azure backup and restore against Stardog 12.2.0 in the serge sandbox.
- Align database backup values with server backups: select the provider under `location.provider`, configure Azure URL Secrets under `location.azure`, and require both `enabled` and `cronjob.enabled` to render scheduled jobs.
- Document verified HTTPS S3-compatible database backup and restore on Stardog
  12.2.0 using `AWS_ENDPOINT_URL_S3` on server pods and hostname-free `s3:///`
  URLs, including certificate trust requirements and the HTTP-only behavior
  when a custom endpoint hostname is included in the S3 URL.

- Support the corrected `customPersistentVolume` and `customPersistentVolumeClaim` backup keys while retaining the misspelled keys with a rendered deprecation warning.
- SAT-894: disable tracing before secret handling in post-install and TLS-init scripts, remove password echoes, and preserve passwords containing whitespace or shell metacharacters.
- Authenticate every backup provisioning command with the mounted admin password, propagate failures, and resume partially completed role/user setup on retries.
- Render explicit and generated image pull secrets together under the hook pod spec and use `clusterDomain` in its hostname.
- Emit outbound truststore JVM arguments and properties whenever trust is enabled, independently of inbound TLS. Keep keystore arguments scoped to inbound TLS.
- Add regression coverage for outbound-only trust, JWT false/default values, hook configuration, and credential secrecy.

## 4.3.0
- Quote replica usernames and credential file paths as literal shell arguments in startup and preStop.
- Mount the outbound truststore and private CA even when inbound TLS is disabled.
- Preserve explicit JWT `autoCreateUsers: false` after promotion and fail the post-install hook if health checks time out.
- Add replica cluster support (Stardog 12.2.0+, beta) through `replicaCluster.*`: run the cluster as a
  read-only replica that pulls from a primary cluster and can be promoted online with
  `stardog-admin cluster promote`. Renders `pack.replicaCluster`, `.primary.address`, `.primary.insecure`,
  and the optional `.sync.interval` / `.promote.quiesce.timeout` into `stardog.properties`.
- The primary's credentials (a superuser on the primary) come from an existing Secret
  (`replicaCluster.primary.credentials.existingSecretName`) or from files on a directly mounted volume such
  as a Key Vault CSI volume (`usernameFile`/`passwordFile`). Stardog only accepts them as plain values in
  `stardog.properties`, so in replica mode the chart moves that file to a memory-backed `emptyDir`
  (`/etc/stardog-runtime`), restricts it to mode 0600, and appends the credentials at pod start with shell
  tracing off. They are never rendered into the ConfigMap, the data volume or the pod log.
- In replica mode the post-install job only waits for the cluster: the admin password and backup user come
  from the primary, and the replica rejects those writes. The backup CronJob is not rendered unless
  `replicaCluster.backup.allow` is set. preStop falls back from the replication credentials to the admin
  secret and finally the default admin password, which a replica still has before its first sync.
- Validation: replica mode requires `cluster.enabled`, a `host:port` primary address, exactly one credential
  source, Stardog 12.2.0 or later (semver tags only), and `backup.credentialsSecret` when backups are
  enabled; it cannot be combined with `global.cachetarget.enabled`, with a `STARDOG_PROPERTIES` override, or
  with `pack.standby`/`pack.readReplica`/`pack.geoReplica` in `stardogProperties`. Enabling it on an existing
  non-replica release requires `replicaCluster.acknowledgeDataLoss=true`, because the first sync drops every
  database the primary does not have.
- In replica mode the JWT config renders `autoCreateUsers: false` for every issuer and omits
  `autoDeleteUsersSchedule`: users come from the primary, and a replica cannot create or delete them. Users
  must exist on the primary (and have synced) before they can log in to the replica; roles from the token
  still apply. The upgrade that sets `replicaCluster.enabled=false` after promotion renders the configured
  values again.
- `pack.replicaCluster*` is now rejected in `stardogProperties`; use the `replicaCluster` values instead.
- `replicaCluster.restartToken` rolls the pods after rotating the primary's credentials, which Stardog only
  reads at startup.
- A literal `replicaCluster.primary.credentials.username` is escaped for `java.util.Properties` (like
  file-sourced values) and must be printable ASCII.
- Add the [replica cluster guide](../../docs/replica-cluster.md): setup, Key Vault credentials, user
  provisioning, credential rotation and the promotion runbook. The install notes link to it.

## 4.2.1
- Add opt-in `gateway.http.timeouts.request` and `gateway.http.timeouts.backendRequest` settings for Stardog routes.
- Add opt-in `gateway.redirectToLaunchpad.timeouts` settings for proxied Launchpad backend routes.
- Update the common chart dependency to `0.1.9` for shared `HTTPRoute` timeout rendering.

## 4.2.0
- Add `admin.existingSecretName`/`admin.existingSecretKey` - the chart no longer requires the admin
  password as a literal Helm value. When set, the chart skips creating its own password Secret and
  mounts the named existing Secret instead (e.g. one synced by the Secrets Store CSI Driver from a
  Key Vault, or created by the operator directly) - same pattern `backup.credentialsSecret` already
  uses. Existence is validated via the same `sdcommon.ensureSecretExists` helper (and the same
  `global.skipSecretValidation` escape hatch) `stardog-license` already relies on.
- `admin.password` (the literal value) is now **deprecated** in favor of `existingSecretName` - a
  literal value is stored in plaintext in the Helm release Secret regardless of where it came from.
  Kept for backward compatibility; not removed.

## 4.1.1
- Update the bundled Log4j2 configuration to write Stardog and ZooKeeper logs through rolling file appenders with size/time rotation and retention cleanup.
- Route root WARN+ records and additional Stardog namespaces (`com.complexible`, `com.stardog`, and `com.clarkparsia`) into `stardog.log`.
- Suppress noisy Tomcat JDBC pool messages and keep BI channel-close warnings capped.

## 4.1.0
- Harden clustered Stardog/ZooKeeper behavior:
  - Change clustered Stardog StatefulSets to use a headless service for stable pod DNS names. This requires the StatefulSet migration when upgrading to `4.1.0` or later from any earlier Stardog chart version -- whether bundled via the umbrella chart or installed standalone.
  - Add chart-managed ZooKeeper session tolerance properties for clustered Stardog upgrades.
  - Reject direct `pack.rejoin.shutdown` and `pack.zookeeper.inactiveOnSuspend` entries in `stardogProperties`; use `cluster.zookeeperSessionTolerance` values instead.
  - Default Stardog StatefulSet `podManagementPolicy` to `Parallel`.
  - Default `pack.rejoin.shutdown=false` through `cluster.zookeeperSessionTolerance.rejoinShutdown`. The product default (`true`) makes Stardog deliberately exit the JVM on every cluster rejoin; Kubernetes' CrashLoopBackOff does not distinguish that from a real crash, so repeated rejoins escalate into exponentially growing pod-restart delays. Confirmed via rolling-restart testing.
  - Leave `pack.zookeeper.inactiveOnSuspend` unset by default so the deployed Stardog version's own default applies; set `cluster.zookeeperSessionTolerance.inactiveOnSuspend` explicitly to override.
  - Add `cluster.zookeeperSessionTolerance.disableDnsCaching` (default `true`) to disable JVM DNS caching for clustered Stardog, so a ZooKeeper client notices a changed ensemble member address (e.g. after a pod restart) instead of retrying a stale one.
- Bug fixes:
  - Fix the backup CronJob's S3 credentials `secretKeyRef` to use `accessKey`/`secretKey`, matching the casing `secret.yaml` actually creates the `<release>-backup-s3-secret` keys with. Previously the backup Job failed with `couldn't find key accesskey in Secret`.
  - Fix a values key typo (`backup.backupCredentialsSecret` instead of `backup.credentialsSecret`) that always evaluated as unset, so the chart kept rendering its own auto-generated backup-credentials Secret even when an install specified an externally managed `credentialsSecret`, leaving an orphaned unused Secret behind.

## 4.0.4
- Give clustered Stardog pods stable `pack.node.address` values through StatefulSet pod DNS and a headless service.
- Render bundled ZooKeeper as a comma-separated headless pod DNS ensemble in `pack.zookeeper.address`.
- Use `global.gateway.domain` as the default domain for the auto-enabled Launchpad redirect hostname when `global.launchpad.enabled=true`.
- Keep `gateway.redirectToLaunchpad.hostname` as the explicit override for the Stardog root-path Launchpad redirect.
- Create Stardog Gateway Certificates in the shared Gateway namespace when `global.gateway.createGateway=false`.
- Honor shared, SPARQL-specific, and template-derived Gateway TLS secret names, and optionally render a separate BI Certificate with `global.gateway.tls.biSecretName`.
- Ensure managed shared Gateway Certificates target `global.gateway.tls.secretName` when it is set, matching the Gateway listener secret.
- Update the common chart dependency to `0.1.7`.

## 4.0.3
- Use deterministic pod-template checksums for chart-managed ConfigMaps and Secrets so no-op Helm upgrades do not restart Stardog pods.
- Restart Stardog pods when chart-managed Stardog configuration or consumed Secret inputs change.

## 4.0.2
- Gated Upgrade
  - Add `upgrade.approval.targetVersion` as a version-scoped replacement for setting `upgrade.automatic` directly in `stardogProperties`.
  - Inject `upgrade.automatic=true` only when `upgrade.approval.targetVersion` exactly matches `image.tag`; mismatched or empty approval values do not inject it.
  - Fail chart rendering when `upgrade.automatic` is set directly in `stardogProperties`.
- Stardog properties default update.
  - Removed pack.node.join.retry.count=15,  default 20
  - Removed pack.node.join.retry.delay=1m,  defualt 3s
- Add support for umbrella-managed external shared Gateway references via `global.gateway.*`.
- Auto-populate shared HTTPS, HTTP redirect, and BI TCP listener `parentRefs` from umbrella values.

## 4.0.1
- Maintenance: update maintainer information.

## 4.0.0
- Refactor:
  - Launchpad, Voicebox, and Zookeeper moved to their respective subcharts.
  - Use common helper library.
  - Support globals from umbrella chart.
- Gateway + BI TLS + redirect '/' to launchpad

## 3.4.1
- Set `GUNICORN_WORKERS` default value.
- Internal template reorganization.
- Provide your own TLS certificate using Kubernetes secret support.
- Remove unnecessary Launchpad v1 code.
- Add support for using external Zookeeper.
- Add `customLivenessProbe` and `customReadinessProbe` for Zookeeper per official documentation.

## 3.4.0
- Enable Stardog server backup using external storage:
  - Azure Storage Account
  - S3
  - Custom Persistent Volumes and Persistent Volume Claims
- Fix Voicebox environment variables issue: "cannot overwrite table with non-table for voicebox.env".
- Ignore minor warnings from BI disconnection.

## 3.3.1
- Change default UUID for Launchpad, Stardog, and Voicebox artifacts.
- Fix vulnerabilities:
  - Default `readOnlyRootFilesystem` to true for Launchpad and Voicebox.

## 3.3.0
- Add Voicebox support.
- Add Launchpad v3 support.
- Upgrade Zookeeper to 3.8.4-debian-12-r17.
- Fix `COOKIE_SECRET` for Launchpad.
- Security fixes:
  - Add support for `readOnlyRootFilesystem`.
  - Add capability `allowPrivilegeEscalation`.

## 3.2.0
- Enable/disable BI endpoint.
- Support BI connection over TLS.
- Stardog is the TLS termination point for BI and SPARQL.
- Improve CI/CD by packaging and deploying Helm chart to JFrog Artifactory on PRs to `main`.
- Add Launchpad environment variables for Azure US Gov cloud support.
- Deprecate Microsoft Entra ID basic mode deployment.

## 3.1.2
- Fix mechanism to override Log4j.

## 3.1.1
- Fix JWT token not mounted properly (basic mode broken) (SAT-451).

## 3.1.0
- Azure AD passthrough mode tested and documented (SAT-411).
- Security: set `runAsNonRootUser` default to true (SAT-416).
- Security: generate JWT token automatically (SAT-420).
- Fixes: consistently use registry + repository constructs (SAT-72, SAT-759).

## 3.0.0
- Include values file organization.
- Launchpad deployment.

## 2.1.0
- Helm chart split from prior repository (helm-charta).

## 2.0.7 (2023-02-14)
- Make imagePullSecrets optional (#77).
- Ignore image pull secret if not passed (#89).
- Add data load and query to smoke tests (#84).

## 2.0.6 (2022-09-02)
- Change Docker URLs to use v2 of the API (#86).

## 2.0.5 (2022-06-07)
- Patch the Zookeeper dependency due to retention policy changes (#71).

## 2.0.4 (2021-12-07)
- Allow additional configmap settings in Stardog configmap (#50).
- Add Stardog server start arguments to the values file (#66).
- Provide params for busybox image used by Stardog init (#60).
- Create tmpDir used by Stardog if it doesn't exist (see values.yaml) (#62).

## 2.0.3 (2021-09-16)
- Use Java G1 GC by default (#56).
- Set JVM active processor count to k8s CPU requests, default to 2 (#51).
- Remove admin password from post-install job output (#48).

## 2.0.2 (2021-06-09)
- Allow user to set annotations and `loadBalancerIP` on service (#46).
- Support tolerations for tainted nodes (#44).
- Tune chart values and settings to improve startup time (#41).
- Make `podManagementPolicy` configurable for StatefulSet (#39).

## 2.0.1 (2020-12-14)
- Fix: installing to a namespace with an existing PVC fails because password was already changed (#35).
- Allow namespace to be specified in values file (#30).

## 2.0.0 (2020-11-17)
- Migrate to ZK chart with ZK 3.5.x (#21).

## 1.0.4 (2020-09-11)
- Use security context on post-install job pod (#25).
- Allow service type to be configurable (#24).

## 1.0.3 (2020-08-21)
- Add option for delay seconds in post-install job (#22).
- Add parameterization to k8s liveness and readiness probes (#19).
- Use templated fullname in post-install job (#17).

## 1.0.2 (2020-06-24)
- Don't include a specific storage class if not specified (#13).
- Only deploy init container if cluster is enabled (#12).
- Allow override of log4j config (#11).
- Allow non-root containers to be deployed (#10).

## 1.0.1 (2020-06-02)
- Add flag to disable Stardog Cluster and ZooKeeper (#7).
- Change default Stardog password via Helm post-install hook (#5).
- Allow user to set termination grace period for Stardog pods (#1).

## 1.0.0
- Initial release.
