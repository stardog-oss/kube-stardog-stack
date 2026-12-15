# Stardog Backup Guide

The chart provides independent server and database backup jobs. `backup.*` configures server backups, including the existing Azure CSI storage option described in sections 1 through 3. `databaseBackup.*` configures individual database backups to Azure Blob or S3 URLs, described in sections 4 and 5. Both can be enabled together.

The Stardog product documentation is authoritative for backup capabilities, supported storage, requirements and limitations for your deployed Stardog version. Consult the [database backup documentation](https://docs.stardog.com/operating-stardog/database-administration/backup-and-restore) and [server backup documentation](https://docs.stardog.com/operating-stardog/server-administration/backup-and-restore). This guide explains Helm configuration; compatibility expectations here do not extend the product's documented support.

Start with [BACKUP_RESTORE_BY_DESTINATION.md](BACKUP_RESTORE_BY_DESTINATION.md)
for a structured existing-PVC, S3, or Azure setup. For the complete destructive
cluster recovery procedure, use
[BACKUP_RESTORE_RUNBOOK.md](BACKUP_RESTORE_RUNBOOK.md).

This guide consolidates every option available in the Helm chart to back up Stardog. All approaches rely on the same CronJob scaffold, so you can start with a single configuration block and then plug in the storage backend that fits your environment.
=======
The chart provides independent server and database backup jobs. `backup.*` configures server backups, including the existing Azure CSI storage option described in sections 1 through 3. `databaseBackup.*` configures individual database backups to an Azure Blob URL, described in section 4. Both can be enabled together.

## 1. Enable the Backup CronJob

At a minimum you need to turn on the feature, create (or reuse) a backup user, and allow the chart to render the CronJob:

```yaml
backup:
  enabled: true
  cronjob:
    enabled: true
```

If you already manage the Stardog backup-user credentials elsewhere, set
`backup.credentialsSecret` to skip creating that Secret. This is not the cloud
storage Secret; cloud credentials use
`backup.location.<destination>.credentialsSecret`.

Every Job logs its configured storage type and non-secret destination details
both when the backup starts and in its final status. Azure logs include the
account, container, protocol, PVC, and mounted path; S3 logs include the bucket,
region, and prefix; generic persistent storage logs include the PVC and mounted
path. Access keys, secret keys, and passwords are never printed.

### Copy-ready restore values

For Azure and generic PersistentVolume backups, each successful backup writes
non-secret restore metadata to the same backup PVC when explicitly enabled:

```text
.restore/backup-<BACKUP_ID>-values.yaml
.restore/latest-values.yaml
```

The file records the backup ID, physical path, destination-specific source
settings, Stardog image tag, data-volume size, timeout, and restore safety
acknowledgement. It deliberately does not contain passwords, storage
credentials, licenses, or Secret values. Configure the feature with:

```yaml
backup:
  restoreMetadata:
    enabled: true
    directory: .restore
    latestFileName: latest-values.yaml
```

For S3, the same feature uploads the files into the configured prefix:

```text
s3://<bucket>/<prefix>/.restore/backup-<BACKUP_ID>-values.yaml
s3://<bucket>/<prefix>/.restore/latest-values.yaml
```

The S3 version also records the Stardog node ID discovered from the completed
backup's `meta/<backup-id>` object, plus the bucket, prefix, region, and the
name of the Kubernetes credentials Secret. The Secret's key values are never
written to S3. When backup uses an external storage Secret, generated restore
values reuse that Secret name so the same Secret can serve both operations.
When backup uses plaintext storage credentials, generated metadata references
a restore-only Secret that must be created before recovery.

Before removing the running installation, copy the latest fragment from any
Stardog pod that mounts the backup PVC:

```bash
kubectl -n NAMESPACE exec POD_NAME -- \
  cat /var/opt/stardog/backups/.restore/latest-values.yaml \
  > restore-values.yaml
```

Review it and keep it with the environment's normal values file. The generated
fragment uses the umbrella chart's `stardog:` key, so install with both files:

```bash
helm upgrade --install RELEASE . \
  --namespace NAMESPACE \
  --values environment-values.yaml \
  --values restore-values.yaml
```

Reset the Stardog and ZooKeeper data PVCs according to `RESTORE.md` before this
install. The metadata makes the recovery point reproducible; it does not perform
the destructive reset.

## 2. Scheduling Options

Adjust timing with the `backup.cronjob` fields:

```yaml
backup:
  cronjob:
    schedule: "0 0 * * *"          # Daily at midnight
    ttlSecondsAfterFinished: 86400 # 1 day
    timeZone: ""                   # Use the cluster time zone
```

Disable the Helm-managed CronJob if another system runs backups:

```yaml
backup:
  cronjob:
    enabled: false
```

## 3. Supported Storage Targets

### AWS S3 (server backups)

S3-compatible storage, including MinIO, is not supported as a direct S3 destination for server backups. Use AWS S3 for this backend. See the authoritative [Stardog S3 server backup documentation](https://docs.stardog.com/operating-stardog/server-administration/backup-and-restore#backup-to-s3), which explicitly excludes on-premises S3 clones. The database-backup compatibility described in [section 5](#5-database-backups-to-s3-urls) applies to database backups only.

Recommended: create a dedicated Secret using the original S3 Secret schema,
then reference it:

```bash
kubectl -n NAMESPACE create secret generic RELEASE-backup-s3-storage \
  --from-literal=bucketName="$S3_BUCKET_NAME" \
  --from-literal=region="$AWS_REGION" \
  --from-literal=accessKey="$AWS_ACCESS_KEY_ID" \
  --from-literal=secretKey="$AWS_SECRET_ACCESS_KEY"
```

```yaml
backup:
  location:
    s3:
      enabled: true
      bucketName: <S3_BUCKET_NAME>
      bucketDir: stardog-backups
      region: <AWS_REGION>
      credentialsSecret: RELEASE-backup-s3-storage
```

The compatibility option is to omit `credentialsSecret` and provide
`accessKey` plus `secretKey` directly. Do not configure both sources.

The external S3 Secret may be shared with restore. Restore can read all four
fields from it. Explicit `bucketName` and `region` restore values override the
corresponding Secret keys.

Existing deployments using `backup.location.aws` remain supported as a
compatibility alias (`accessKeyId`, `secretAccessKey`, and `backupDir` map to
the corresponding S3 fields). New values files should use `location.s3`.

For `us-east-1`, the Job omits the region from Stardog's S3 URI so AWS does not
receive the invalid `us-east-1` `LocationConstraint` during automatic bucket
creation. Other regions continue to include the configured region explicitly.

The CronJob requires exactly one of `location.s3`/`location.aws`,
`location.azure`, or `location.persistentVolume`. Helm rendering fails if none
or more than one is enabled, rather than creating a Job that performs no
backup.

### Generic Persistent Volume

If you already maintain a `PersistentVolumeClaim`, point the chart at it:

```yaml
backup:
  location:
    persistentVolume:
      enabled: true
      customPersistentVolumeClaim: <PVC_NAME>
```

To let the chart create the PVC, provide the StorageClass and PersistentVolume it should bind to:

```yaml
backup:
  location:
    persistentVolume:
      enabled: true
      customStorageClass: <STORAGE_CLASS>
      customPersistentVolume: <PERSISTENT_VOLUME>
      persistentVolumeClaim:
        capacity: 10Gi
        accessModes:
          - ReadWriteMany
```

The chart creates only the PVC; the PV and StorageClass must already exist. The PVC requests `10Gi` and `ReadWriteMany` by default. Set capacity and access modes to match your existing PV. The PVC explicitly binds to the supplied PV through `volumeName`. Missing PV or StorageClass values cause Helm rendering to fail when creating a PVC. An existing claim takes precedence over these creation settings and prevents PVC creation. The StatefulSet and backup CronJob use the same resolved claim name.

The misspelled keys `customPersitentVolume` and `customPersitentVolumeClaim` remain supported for backward compatibility and are deprecated. Use the correctly spelled `customPersistentVolume` and `customPersistentVolumeClaim` keys in new values files. If both claim keys are set, the correctly spelled claim key takes precedence. When either legacy key is used, Helm includes a deprecation warning in the rendered StatefulSet output and install/upgrade notes. The misspelled keys will be removed in a future chart release.

Ensure the storage supports `ReadWriteMany` access and size it appropriately for your retention plan.

### Azure Blob Storage through CSI (AKS server backups)

Recommended: store the account credentials in a separate Secret using the same
key names as the original chart-managed Secret:

```bash
kubectl -n NAMESPACE create secret generic RELEASE-backup-azure-storage \
  --from-literal=accountname="$STORAGE_ACCOUNT_NAME" \
  --from-literal=accountkey="$STORAGE_ACCOUNT_KEY"
```

Reference it with `backup.location.azure.credentialsSecret`. The compatibility
option is a plain `accountKey`; do not configure both sources.

The external Azure Secret may be shared with direct Azure restore when the
same account and permissions apply.

Azure backups are backed by a CSI-mounted PersistentVolume. The high-level flow is:

1. Provision the storage account and container.
2. Grant the AKS cluster access.
3. Install the Azure Blob CSI driver.
4. Supply the storage credentials to the Helm chart.

#### Environment Variables

Set these for the scripts below (replace the sample values):

| Variable | Description |
| --- | --- |
| `RESOURCE_GROUP` | Resource group for the storage account |
| `AKS_RESOURCE_GROUP` | Resource group that hosts the AKS cluster |
| `AKS_CLUSTER` | AKS cluster name |
| `LOCATION` | Azure region |
| `STORAGE_ACCOUNT_NAME` | Storage account name |
| `STORAGE_ACCOUNT_KEY` | Storage account key (populated later) |
| `CONTAINER_NAME` | Blob container name |

Example:

```bash
export RESOURCE_GROUP="stardogBackupRG"
export AKS_RESOURCE_GROUP="dev-stardog-aks-rg"
export AKS_CLUSTER="dev-aks"
export LOCATION="eastus"
export STORAGE_ACCOUNT_NAME="stardogbackups"
export CONTAINER_NAME="stardog-server-backup"
```

#### Create the Storage Account and Container

```bash
az group create --name "$RESOURCE_GROUP" --location "$LOCATION"           # optional
az storage account create \
  --name "$STORAGE_ACCOUNT_NAME" \
  --resource-group "$RESOURCE_GROUP" \
  --location "$LOCATION" \
  --sku Standard_LRS \
  --kind StorageV2
az storage container create \
  --name "$CONTAINER_NAME" \
  --account-name "$STORAGE_ACCOUNT_NAME" \
  --public-access off
```

#### Grant AKS Access to the Storage Account

```bash
AKS_MI_OBJECT_ID=$(
  az aks show \
    --name "$AKS_CLUSTER" \
    --resource-group "$AKS_RESOURCE_GROUP" \
    --query identityProfile.kubeletidentity.objectId -o tsv
)

STORAGE_SCOPE=$(
  az storage account show \
    --name "$STORAGE_ACCOUNT_NAME" \
    --resource-group "$RESOURCE_GROUP" \
    --query id -o tsv
)

az role assignment create \
  --assignee "$AKS_MI_OBJECT_ID" \
  --role "Storage Blob Data Contributor" \
  --scope "$STORAGE_SCOPE"

STORAGE_ACCOUNT_KEY=$(
  az storage account keys list \
    --account-name "$STORAGE_ACCOUNT_NAME" \
    --resource-group "$RESOURCE_GROUP" \
    --query "[0].value" -o tsv
)
```

Keep the account key available only long enough to create the Kubernetes
Secret. Do not place it in committed Helm values.

#### Install the Azure Blob CSI Driver

```bash
helm repo add azureblob-csi-driver https://raw.githubusercontent.com/kubernetes-sigs/blob-csi-driver/master/charts
helm repo update
helm install blob-csi-driver azureblob-csi-driver/blob-csi-driver \
  --namespace kube-system \
  --set controller.replicas=1
```

#### Configure the Helm Chart

```yaml
backup:
  location:
    azure:
      enabled: true
      accountName: <STORAGE_ACCOUNT_NAME>
      credentialsSecret: RELEASE-backup-azure-storage
      containerName: <CONTAINER_NAME>
```

The chart ships with sane defaults for the StorageClass, PersistentVolume, and PVC it creates for Azure backups. Override capacity if needed:

```yaml
backup:
  location:
    azure:
      persistentVolume:
        capacity: 1Ti
      persistentVolumeClaim:
        capacity: 1Ti
```

If you require full control over the storage objects, fall back to the generic PersistentVolume configuration from earlier in this guide.

Azure `accountName` takes precedence when set. If omitted, the chart reads
`accountname` from the configured `credentialsSecret` in the release namespace.
Secret lookup requires cluster access; for offline `helm template`, set
`accountName` explicitly (or use a server-side dry run against the cluster).

### Automatic S3 source node identity

With S3 restore metadata enabled, leave `backup.restoreMetadata.s3NodeId` empty:

```yaml
stardog:
  backup:
    restoreMetadata:
      enabled: true
      s3NodeId: ""
```

The Job reads pod 0's `stardog.node-id` through a read-only mount of its data
PVC and sends the backup request through a dedicated Service selecting that
same pod. Required pod affinity places the Job on the source node, allowing
the chart's ReadWriteOnce data PVC to be shared. The Job inherits the source
pod's node selector and tolerations. That node needs spare capacity for the
Job's 300m CPU and 250Mi memory request.

The UUID is captured before backup and checked again before metadata is
written. Missing, invalid, changed, or conflicting identities fail metadata
generation; the Job never selects a node from older backups in the bucket.
This supports Stardog output that reports only `saved to BUCKET and key PREFIX`.
No extra Kubernetes API permissions or manual UUID lookup are required.

An explicit `s3NodeId` remains an override for installations that cannot mount
the source PVC in the backup Job. In that mode no discovery Service or source
PVC mount is created, and the operator must supply the UUID of a node actually
participating in the backup and update it when that identity changes.

## 4. Database Backups to Azure Blob URLs

When installing the umbrella chart, nest the `databaseBackup` examples below under `stardog:`. The quickstart values template includes a commented example.

This option runs `stardog-admin db backup --to <url> <database>` for each selected database. It uses [Stardog's Azure Blob backup URL](https://docs.stardog.com/operating-stardog/database-administration/backup-and-restore#backup-to-azure-blob-storage), requires no CSI volume, and is independent of `backup.enabled`. These are full individual database backups, including database metadata. They do not replace server backups or provide a full-system restore.

### Credentials and destination

Create two existing Kubernetes Secrets in the Helm release namespace:

- A Stardog credential Secret with `username` and `password` keys. This feature uses an existing Stardog user; it does not provision a user or change the server backup role.
- A destination Secret with a `url` key containing the complete URL, including its SAS token:

  ```text
  https://<storage-account>.blob.core.windows.net/<container>/<prefix>?<SAS-token>
  ```

Keep the SAS token URL-encoded as issued by Azure. The container must exist, the token must allow the backup's storage operations, and the Stardog server nodes must be able to reach it. Choose a prefix unique to this Stardog deployment. For a non-default Azure scheme or host, set `backup.azure.scheme` or `backup.azure.host` in `stardogProperties` as described by Stardog.

The Stardog user needs `execute` permission on `admin:<database>` for every selected database. Discovery also needs `read` on `db:<database>` for every database that should appear. For all current and future databases, an administrator can provision a dedicated role:

```bash
stardog-admin role add database-backup
stardog-admin role grant -a execute -o 'admin:*' -- database-backup
stardog-admin role grant -a read -o 'db:*' -- database-backup
stardog-admin user addrole -R database-backup -- <EXISTING_BACKUP_USER>
```

Authenticate these commands as your Stardog administrator. For a fixed list, scope the grants to those database names instead of `*`. Database administration permission also permits operations such as optimize and online/offline; it is broader than a backup-only permission. See the [Stardog security model](https://docs.stardog.com/operating-stardog/security/security-model).

### Multiple schedules and database selection

Each schedule creates its own CronJob. Names must be unique lowercase DNS labels of at most 20 characters. Supply `databases: []` explicitly to discover every database visible to the backup user on each run, including databases created after installation. Supply a non-empty list to back up just those databases.

Database names must be unique within each schedule. The same database can appear in different schedules because each execution uses its own destination prefix.

```yaml
databaseBackup:
  enabled: true
  credentialsSecret: database-backup-user
  location:
    provider: azure
    azure:
      existingSecretName: azure-database-backup
      existingSecretKey: url
  cronjob:
    enabled: true
    timeZone: America/Toronto
  schedules:
    - name: database1-daily
      schedule: "0 1 * * *"
      databases: [database1]
    - name: database2-alternate
      schedule: "0 2 */2 * *"
      databases: [database2]
    - name: weekly-all
      schedule: "0 3 * * 0"
      databases: []
```

The `*/2` day-of-month expression selects alternating dates within each month, starting on the first. It is not a strict 48-hour interval across month boundaries. Cron scheduling does not express a continuous every-other-day interval; use an external interval scheduler if that timing is required. `timeZone` uses Kubernetes `spec.timeZone`, requiring Kubernetes 1.27 or later for stable support.

All schedules share the Stardog credentials, provider, destination, time zone, suspend flag and job TTL. Set both `databaseBackup.enabled: true` and `databaseBackup.cronjob.enabled: true` to render the jobs, matching the server-backup enablement pattern. The `schedules` list replaces the default daily schedule when supplied. Set `databaseBackup.cronjob.suspend: true` to suspend all database backup schedules.

Each execution appends its pod name to the configured prefix before the URL query string. Backups are stored under `<prefix>/<pod-name>/<database>/...`. This is required because Stardog's Azure writer rejects existing blobs at the same path. Retries and overlapping schedules get independent paths. Pod logs print the run identifier so the backup can be located without printing its SAS token. Configure Azure lifecycle management separately if you need retention or expiry of old runs.

Each CronJob forbids overlapping runs of itself. Different schedules can run concurrently; avoid assigning the same database to overlapping schedules to reduce server load. Databases are backed up sequentially within one job. The job attempts the remaining databases after an individual backup fails and finishes with a nonzero status if any backup failed. Discovery errors, unrecognized database-list output and an empty visible database list also fail the job rather than reporting a successful backup.

The URL is injected through a Secret reference and is never embedded in the CronJob command. Shell tracing is disabled, and CLI backup output is suppressed because it can include the destination token. Pod logs report only the database and success or failure. Investigate failures in the Stardog server logs. Rotate an expiring SAS token by updating the destination Secret; future jobs read the current value.

### Clusters and restore

A database backup needs only one node to produce the backup. Each schedule runs one client Job against the Stardog Service; the receiving server node writes the Azure backup. File-based server backups can still replicate across cluster nodes independently.

In the tested Stardog 12.2.0 implementation, `pack.backups.replicated.scheme` defaults to `file`. Stardog replicates a database backup only when its destination URI scheme matches this setting. HTTPS Azure URLs therefore remain on the receiving node with the default configuration. No `stardogProperties` override is needed, and this chart does not change server-backup replication.

The chart rejects explicit `http` or `https` replication schemes for clustered Azure database backups, as they would send the same destination to multiple nodes. It also rejects ambiguous duplicate assignments. An explicit `file` setting preserves file-based server-backup replication; an explicit `none` remains accepted if the operator intentionally disables all backup replication, but is not required by database backups.

The [cluster backup documentation](https://docs.stardog.com/high-availability-cluster/operating-the-cluster/#backing-up-the-cluster) describes replication more broadly. The scheme-specific behavior above was verified against the deployed 12.2.0 server's configuration and replication implementation; older versions have not been validated. In a replica cluster, use a user and permissions provisioned on the primary; the new Job does not attempt to create them.

### Required TLS

When `tls.sparql.required: true`, the backup client connects through HTTPS on `ports.serverssl`; the main Stardog Service exposes this port when SPARQL TLS is enabled. The default endpoint uses the Service's full DNS name, which must be included in the server certificate's subject alternative names. To use a different certificate-matching address, set `databaseBackup.serverUrl`, for example `https://sparql.example.com:443`. A plaintext override is rejected when TLS is required.

For private certificates, the Job initializes a JVM trust store from the standard JVM roots and the configured `tls.truststore.caSecretName`/`caSecretKey` when trust-store support is enabled. Otherwise it imports the public `tls.crt` chain from the resolved SPARQL TLS Secret. Only the selected public certificate key is mounted, not `tls.key`. This store is memory-backed and supplied to the backup CLI through `JAVA_TOOL_OPTIONS`; certificate and hostname verification remain enabled. If neither certificate Secret is configured, the client uses the image's default JVM roots. Deployments using a prebuilt private server keystore must supply the corresponding CA Secret or use a publicly trusted server certificate.

### Restore

Use `stardog-admin db restore` with the full database backup URL and an appropriate SAS token to restore a database, following [Stardog's restore instructions](https://docs.stardog.com/operating-stardog/database-administration/backup-and-restore#restore-from-azure-blob-storage). The Azure backup URL points to `<prefix>/<pod-name>/<database>?<SAS-token>`. Inspect the Blob directory containing `backup.metadata.bk`; do not use the shared root prefix. Restore is an operator action and is not run by this chart.

## 5. Database Backups to S3 URLs

S3 uses the same database discovery, explicit selection, multiple schedules, per-pod destination prefixes, TLS connection to Stardog, and failure reporting as Azure. Select `databaseBackup.location.provider: s3` and reference a Secret containing the complete destination URL. The Azure destination Secret is not required in S3 mode. Existing server backups under `backup.location.s3` remain independent.

```yaml
databaseBackup:
  enabled: true
  credentialsSecret: database-backup-user # Stardog username/password, as in section 4.
  location:
    provider: s3
    s3:
      existingSecretName: s3-database-backup
      existingSecretKey: url
  cronjob:
    enabled: true
    timeZone: America/Toronto
  schedules:
    - name: daily
      schedule: "0 1 * * *"
      databases: [database1]
    - name: weekly-all
      schedule: "0 3 * * 0"
      databases: []
```

Nest this block under `stardog:` for the umbrella chart. Create the Stardog user and credential Secret as described in section 4. The destination Secret's `url` key follows [Stardog's S3 URL syntax](https://docs.stardog.com/operating-stardog/database-administration/backup-and-restore#backup-to-s3):

```text
s3:///<bucket>/<prefix>?region=<region>&AWS_ACCESS_KEY_ID=<encoded-access-key>&AWS_SECRET_ACCESS_KEY=<encoded-secret-key>
```

For AWS S3, the authority is empty: use three slashes before the bucket. Create the bucket first and grant the credentials access to its backup prefix. Store the full URL in an existing Kubernetes Secret in the release namespace; the chart does not render the access/secret keys into values, scripts or pod logs. Both keys must be present together and non-empty. The runner rejects partial credentials, duplicate region/credential parameters, whitespace and URL fragments before calling Stardog.

Percent-encode each key value and prefix path segment separately, especially `+`, `/`, `=`, `&`, spaces and non-ASCII bytes. For example, a secret containing `a+b/c=d&x` becomes `a%2Bb%2Fc%3Dd%26x`. Do not encode the entire URL or encode an already encoded value again. The runner preserves these encoded values exactly and passes the final URL as one argument. Keep `region` as a non-empty lowercase region identifier, for example `us-east-1`.

### S3-compatible endpoints

In principle, database backup and restore should work with any S3-compatible storage that implements the required S3 APIs and meets Stardog's endpoint and transport requirements. Only MinIO has been tested with this chart's S3-compatible database-backup path; other implementations have not been validated. This is an expectation of compatibility, not a guarantee of product support. The [Stardog S3 database backup documentation](https://docs.stardog.com/operating-stardog/database-administration/backup-and-restore#backup-to-s3) and [S3 database restore documentation](https://docs.stardog.com/operating-stardog/database-administration/backup-and-restore#restore-from-s3) remain authoritative for supported behavior and limitations.

This compatibility expectation does not apply to [S3 server backups](#aws-s3-server-backups), which do not support S3-compatible storage.

#### HTTPS endpoints

For an HTTPS S3-compatible endpoint, configure the endpoint on every Stardog server pod and leave the authority in the destination Secret's `url` empty. For the umbrella chart:

```yaml
stardog:
  environmentVariables:
    AWS_ENDPOINT_URL_S3: https://minio.example.internal:443
```

For the standalone Stardog chart, omit the outer `stardog:` key. Merge this setting into any existing `environmentVariables` map. Apply a Helm upgrade so the server pods restart with the endpoint setting. Setting it only on the backup CronJob does not configure the server that writes or restores the backup.

The destination Secret must use three slashes before the bucket, with no endpoint hostname or port:

```text
s3:///<bucket>/<prefix>?region=us-east-1&AWS_ACCESS_KEY_ID=<encoded-access-key>&AWS_SECRET_ACCESS_KEY=<encoded-secret-key>
```

Direct HTTPS backup and restore with certificate verification were verified against MinIO using Stardog **12.2.0** and chart **1.5.0-rc.152**, without a proxy. This uses the [AWS SDK for Java endpoint configuration](https://docs.aws.amazon.com/sdk-for-java/latest/developer-guide/endpoint-config.html), rather than an explicitly documented Stardog HTTPS option. Verify it on other Stardog versions. The HTTPS certificate chain must be trusted by the server JVM and match the endpoint hostname; do not disable certificate verification.

Keep this endpoint setting on every server node that may perform a backup or restore. Restore URLs also omit the authority: `s3:///<bucket>/<prefix>/<backup-pod-name>/<database>?region=...`, with credentials as appropriate. An offline restore process needs the endpoint setting in its own environment. The setting applies to S3 SDK clients in that process that honor external endpoint configuration, so assess other S3 integrations before changing it.

#### Hostname in the S3 URL forces HTTP in Stardog 12.2.0

The documented custom-endpoint URL syntax includes a hostname and explicit port:

```text
s3://minio.example.internal:9000/<bucket>/<prefix>?region=us-east-1&AWS_ACCESS_KEY_ID=<encoded-access-key>&AWS_SECRET_ACCESS_KEY=<encoded-secret-key>
```

In the inspected Stardog 12.2.0 implementation, this form hardcodes `http://host:port` for both synchronous and asynchronous S3 clients. It overrides `AWS_ENDPOINT_URL_S3`; even port `443` does not enable TLS. This is a limitation of Stardog's custom-endpoint construction, not a requirement of S3 or MinIO. For HTTPS, use the hostname-free URL and server environment setting above. Keep an existing HTTPS storage endpoint configured for HTTPS.

The endpoint must be reachable from the Stardog server nodes. The CronJob's connection to Stardog honors required SPARQL TLS independently of the server's connection to S3 storage.

### IAM roles on the Stardog server

Stardog documents instance-role S3 database backup and restore support starting in **9.1**. For that mode, omit both URL credential parameters:

```text
s3:///<bucket>/<prefix>?region=us-east-1
```

The Stardog server performs the S3 calls. Its EC2 instance profile must provide the required bucket/prefix permissions and its metadata service must be accessible to the server process. Assigning a role only to the CronJob will not authenticate the backup writer.

The inspected S3 implementation uses `InstanceProfileCredentialsProvider` when keys are absent, rather than the SDK's general default credential chain. Do not assume environment credentials, IRSA/web-identity tokens, EKS Pod Identity or a shared credentials file will work with that version. Verify the deployed Stardog version's credential provider before using a different runtime identity mechanism. This storage identity is separate from JWT/service-principal authentication to Stardog.

Explicit URL keys take precedence over the instance role; invalid supplied keys do not fall back to IAM. The documented key pair uses basic access credentials. The runner rejects `AWS_SESSION_TOKEN` because the inspected server URL parser does not construct session credentials. This chart does not mint or rotate AWS credentials.

### Replication, retention and restore

With the default `pack.backups.replicated.scheme=file`, an `s3://` database backup runs on one receiving server node while file-based server backups can still replicate. The chart rejects an explicit `s3` replication scheme in cluster mode, which would make multiple nodes write the same destination, and rejects ambiguous assignments. It does not change server configuration automatically.

The final destination is `<prefix>/<backup-pod-name>/<database>/...`. Use an S3 lifecycle policy to retain or expire old runs. To restore a database, point `stardog-admin db restore` at the database directory, using a credential-bearing URL or the server instance role as appropriate:

```bash
stardog-admin --server "$STARDOG_SERVER" db restore \
  -u "$STARDOG_USERNAME" -p "$STARDOG_PASSWORD" \
  -n restored_database -- "$S3_DATABASE_BACKUP_URL"
```

`S3_DATABASE_BACKUP_URL` has the form `s3:///<bucket>/<prefix>/<backup-pod-name>/<database>?region=...`, with encoded credentials appended if needed. Follow [Stardog's S3 restore instructions](https://docs.stardog.com/operating-stardog/database-administration/backup-and-restore#restore-from-s3); restore permissions differ from the backup user's permissions. Keep shell tracing off when handling the URL.

### Provider extensions

SAT-715 supplies Azure and the shared framework; SAT-913 adds S3. GCP is tracked in SAT-914 and is not accepted as a provider yet. GCP will additionally need its credentials file mounted on the Stardog server nodes at the path referenced by `GOOGLE_APPLICATION_CREDENTIALS`; mounting it only in the CronJob would not be sufficient. Provider-specific validation and credential injection stay separate from schedules and the database loop.
