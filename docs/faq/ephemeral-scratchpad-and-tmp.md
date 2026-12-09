# Ephemeral storage for Stardog scratchpad and temporary files

This guide configures ephemeral storage using the chart's existing values. No Helm chart changes are required. Here, scratchpad means Stardog's query spilling directory, configured by `spilling.dir`.

Ephemeral query spilling is opt-in. Upgrading the chart alone does not switch spilling storage: without an explicit override, spilling remains on the Stardog home PVC. JVM temporary storage already uses disk-backed `emptyDir` by default. These are separate settings.

An `emptyDir` uses the node filesystem backing kubelet storage; it does not select a dedicated local SSD or guarantee better performance.

## Existing behavior

- `tmpDir.local: true` is the default. The chart mounts a disk-backed `emptyDir` at `tmpDir.path` and sets `java.io.tmpdir` for Stardog.
- The default temporary path is `/var/opt/stardog/tmp-123456789`. It does not need to be `/tmp`.
- Stardog's spilling directory defaults to `$STARDOG_HOME/.spilling`. Without an additional mount or a property override, this resides on the Stardog home PVC.
- `extraVolumes`, `extraVolumeMounts`, and `stardogProperties` can configure ephemeral spilling storage.
- `resources` accepts Kubernetes `ephemeral-storage` requests and limits.

## Opt in to ephemeral query spilling

Merge the following into the values for the umbrella chart. The capacities are examples, not sizing recommendations. The added `scratchpad` volume and mount switch query spilling from the home PVC to disk-backed `emptyDir`. The mount changes the storage even though the spilling path remains the same; the `tmpDir` entries restate existing defaults.

```yaml
stardog:
  # Existing chart-managed emptyDir for JVM temporary files.
  tmpDir:
    local: true
    path: /var/opt/stardog/tmp-123456789

  # Separate emptyDir for query spilling.
  extraVolumes:
    - name: scratchpad
      emptyDir:
        sizeLimit: 20Gi

  extraVolumeMounts:
    - name: scratchpad
      mountPath: /var/opt/stardog/.spilling

  stardogProperties: |
    spilling.dir=/var/opt/stardog/.spilling

  resources:
    requests:
      cpu: 1
      memory: 1Gi
      ephemeral-storage: 25Gi
    limits:
      cpu: 2
      memory: 2Gi
      ephemeral-storage: 40Gi
```

For the standalone Stardog chart, remove the outer `stardog:` key and unindent its contents.

Preserve existing resource settings and append the spilling property to existing `stardogProperties` content. Helm replaces lists and strings, so merge existing extra volumes and mounts into these lists rather than replacing them accidentally. If `stardogHome` is customized, adjust the spilling path accordingly.

Each Pod gets its own ephemeral volumes. The Stardog home PVC continues to store database data. Mounting over an existing `.spilling` directory hides its PVC contents while the mount is present; it does not delete or migrate those contents.

## Switch an existing deployment

1. Save the current values used to deploy the release. Check the existing spilling path, available node storage, storage usage under representative concurrent queries, and any custom volume mounts. Do not change the database data volume.
2. Merge the opt-in example into the complete release values, preserving existing properties, volumes, mounts, CPU, and memory settings. Set `sizeLimit` and `ephemeral-storage` requests and limits for the expected peak workload, with headroom for JVM temporary files, logs, and writable container layers. Leave `medium` unset so spilling uses disk rather than RAM.
3. Render and review the chart with those values before applying it. Confirm that only the spilling directory gains the new mount, every Pod has its own `emptyDir`, and database storage still uses its existing PVC. Use the same chart and release configuration as your installation; for the standalone chart, remove the outer `stardog:` key.
4. Apply the updated values through your normal Helm upgrade process. For example, from the repository root for an umbrella-chart release:

   ```bash
   helm upgrade RELEASE . \
     --namespace NAMESPACE \
     --values release-values.yaml \
     --wait --timeout 10m
   ```

   Replace `RELEASE` and `NAMESPACE` with the existing release details. `release-values.yaml` must contain the complete intended release configuration. For a standalone release, use `./charts/stardog` as the chart path. The Pod template change triggers replacement under the default rolling update strategy. Plan around active queries and loads, and follow any custom update strategy used by your deployment.
5. After replacement, verify that each Stardog Pod is Ready, its spilling mount references the `scratchpad` `emptyDir`, and the configured `spilling.dir` matches that mount. Confirm that the original database PVCs remain attached. Run a representative workload that actually spills and monitor the spill filesystem's free space, Pod ephemeral-storage usage, and eviction events. Monitoring only the home PVC does not cover a separate spilling filesystem.

Spill files are temporary working data and are not migrated by this switch. Pod replacement interrupts work on that Pod. Files hidden beneath the new mount remain on the PVC; do not delete them while Stardog may still be using them.

## Switch back to PVC-backed spilling

1. Restore the previous spilling configuration in the complete release values: remove only the added `scratchpad` volume and its mount, and restore the previous `spilling.dir` setting. If you previously used the default, omit the added property so Stardog uses `$STARDOG_HOME/.spilling` again. Preserve unrelated volumes, mounts, and properties, and confirm that the PVC has enough free space.
2. Review the rendered configuration and apply the values through the same Helm upgrade process. This changes the Pod template again; plan for another Pod replacement and interruption of active work.
3. Verify that the spilling path is on the intended PVC, the database PVCs are unchanged, and the replacement Pods are Ready. Run a representative spilling workload and monitor storage usage.

Returning to the PVC does not recover in-flight work from the ephemeral directory. Its files are removed when the old Pod is deleted. Restore or resize ephemeral-storage requests and limits only after accounting for any remaining ephemeral volumes, including the default JVM temporary directory.

## Optional: give the temporary directory a size limit

The built-in temporary volume renders `emptyDir: {}` and does not expose `sizeLimit`. To set a per-volume limit without changing templates, disable that mount and supply an equivalent volume through the extension values:

```yaml
stardog:
  tmpDir:
    local: false
    path: /var/opt/stardog/tmp-123456789

  extraVolumes:
    - name: scratchpad
      emptyDir:
        sizeLimit: 20Gi
    - name: stardog-tmp
      emptyDir:
        sizeLimit: 10Gi

  extraVolumeMounts:
    - name: scratchpad
      mountPath: /var/opt/stardog/.spilling
    - name: stardog-tmp
      mountPath: /var/opt/stardog/tmp-123456789

  stardogProperties: |
    spilling.dir=/var/opt/stardog/.spilling
```

Retain the resource configuration from the first example, adjusted for the workload. In this configuration, `local: false` disables only the chart-managed temporary mount. The explicit `stardog-tmp` mount still makes the configured temporary path ephemeral, and the chart still sets `java.io.tmpdir` to that path.

Do not leave `local: true` when supplying a second mount at the same temporary path. Use unique volume names and avoid mounting a temporary volume over the entire Stardog home directory.

## Capacity and lifecycle

Use disk-backed `emptyDir` by leaving `medium` unset. `medium: Memory` uses RAM and counts against container memory, competing with the JVM.

`sizeLimit` bounds an individual volume but does not reserve storage on a node. The `ephemeral-storage` request informs scheduling. The limit must allow for both temporary volumes as well as container logs and the writable container layer. Node storage pressure can cause eviction or storage exhaustion even before an individual volume reaches its configured limit.

Files survive a container restart within the same Pod. They are removed when that Pod is removed or replaced, including during a rollout. Queries and loads can fail when temporary storage is exhausted, so size both directories for representative peak workloads and monitor usage and Pod eviction events.

An `emptyDir` uses the node filesystem backing kubelet storage. It does not select a dedicated SSD or guarantee a particular I/O performance level.
