# Ephemeral storage for Stardog scratchpad and temporary files

This guide configures ephemeral storage using the chart's existing values. No Helm chart changes are required. Here, scratchpad means Stardog's query spilling directory, configured by `spilling.dir`.

## Existing behavior

- `tmpDir.local: true` is the default. The chart mounts a disk-backed `emptyDir` at `tmpDir.path` and sets `java.io.tmpdir` for Stardog.
- The default temporary path is `/var/opt/stardog/tmp-123456789`. It does not need to be `/tmp`.
- Stardog's spilling directory defaults to `$STARDOG_HOME/.spilling`. Without an additional mount or a property override, this resides on the Stardog home PVC.
- `extraVolumes`, `extraVolumeMounts`, and `stardogProperties` can configure ephemeral spilling storage.
- `resources` accepts Kubernetes `ephemeral-storage` requests and limits.

## Configure ephemeral scratchpad and temporary storage

Merge the following into the values for the umbrella chart. The capacities are examples, not sizing recommendations.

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



