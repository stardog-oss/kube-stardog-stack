# Stardog Backup Guide

The chart provides independent server and database backup jobs. `backup.*` configures server backups, including the existing Azure CSI storage option described in sections 1 through 3. `databaseBackup.*` configures individual database backups to an Azure Blob URL, described in section 4. Both can be enabled together.

## 1. Enable the Backup CronJob

At a minimum you need to turn on the feature, create (or reuse) a backup user, and allow the chart to render the CronJob:

```yaml
backup:
  enabled: true
  cronjob:
    enabled: true
```

If you already manage credentials elsewhere, set `backup.credentialsSecret` to skip creating one.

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

### AWS S3

```yaml
backup:
  location:
    s3:
      enabled: true
      bucketName: <S3_BUCKET_NAME>
      bucketDir: stardog-backups
      region: <AWS_REGION>
      accessKey: <S3_ACCESS_KEY>
      secretKey: <S3_SECRET_KEY>
```

### Generic Persistent Volume

If you already maintain a `PersistentVolumeClaim`, point the chart at it:

```yaml
backup:
  location:
    persistentVolume:
      enabled: true
      customPersitentVolumeClaim: <PVC_NAME>
```

To let the chart create the PVC, provide the StorageClass and PersistentVolume it should bind to:

```yaml
backup:
  location:
    persistentVolume:
      enabled: true
      customStorageClass: <STORAGE_CLASS>
      customPersitentVolume: <PERSISTENT_VOLUME>
```

Ensure the storage supports `ReadWriteMany` access and size it appropriately for your retention plan.

### Azure Blob Storage through CSI (AKS server backups)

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

Keep the account key handy for the Helm values.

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
      accountKey: <STORAGE_ACCOUNT_KEY>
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

Use `stardog-admin db restore` with the full database backup URL and an appropriate SAS token to restore a database, following [Stardog's restore instructions](https://docs.stardog.com/operating-stardog/database-administration/backup-and-restore#restore-from-azure-blob-storage). For the tested Azure layout, the URL points to `<prefix>/<pod-name>/<database>?<SAS-token>`. Inspect the Blob directory containing `backup.metadata.bk`; do not use the shared root prefix. Restore is an operator action and is not run by this chart.

### Validation

Validated on December 1, 2026 in the `serge` sandbox with Stardog 12.2.0 and real Azure Blob Storage. The existing deployment was read-only, so the test used an isolated standalone pod with disposable storage and the sandbox image/license. The Helm release and existing server configuration were not upgraded.

The live run preceded the final values alignment under `location.*` and addition of `cronjob.enabled`. After alignment, all chart tests, rendered-command script checks and Helm lint passed; the live Azure test was not repeated. The backup runner was unchanged by that alignment.

- Rendered three schedules: daily for one database, alternating calendar dates for another, and discovery of all databases visible to a restricted test user. Manually started Jobs from the suspended CronJobs; all three completed successfully.
- Confirmed separate execution prefixes for repeated backups of the same databases. The first live test exposed Azure's refusal to overwrite existing blobs, which the per-pod prefix fixes.
- Restored both databases under new names from the discovery Job's Azure backups and verified the seeded triples matched.
- Checked job logs for credential leakage. Local regression tests also exercise discovery errors, individual backup failures, URL argument handling, unique execution paths and unchanged CSI resources.

This validates the Azure backup/restore path and rendered Jobs. It does not validate an HA or replica deployment, elapsed cron scheduling, older Stardog versions, or S3/GCP providers.

### Provider extensions

SAT-715 implements `databaseBackup.location.provider: azure`. S3 and GCP database backup support are separate follow-ups; neither value is accepted yet. Provider validation and credential injection are separate from the shared database selection, scheduling and `db backup --to` runner. S3 can add its documented URL and optional IAM authentication; GCP additionally needs its credentials file mounted on the Stardog server nodes at the path referenced by `GOOGLE_APPLICATION_CREDENTIALS`. A file mounted only in the CronJob would not be sufficient. These extensions do not require changing the server backup configuration or the schedule format.
