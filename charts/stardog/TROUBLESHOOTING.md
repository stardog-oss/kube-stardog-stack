# Stardog troubleshooting

Use this guide for Stardog connectivity checks, diagnostic logging, and recovery
when a pod cannot start normally.

- [Connectivity checks](#connectivity-checks)
- [Debug logging and crash inspection](#debug-logging-and-crash-inspection)
- [Pod recovery with shell and safe modes](#pod-recovery-with-shell-and-safe-modes)
- [Related troubleshooting](#related-troubleshooting)

## Connectivity checks

The following examples use a sample deployment domain. Replace the hostnames,
namespace and release names with those for your deployment.

### SPARQL over HTTPS

```bash
curl -vk https://sparql.profile-01e.sd-testlab.com/admin/healthcheck
```

### DNS resolution

```bash
dig +short sparql.profile-01e.sd-testlab.com
dig +short bi.profile-01e.sd-testlab.com
```

### BI port reachability

```bash
nc -vz -G 5 bi.profile-01e.sd-testlab.com 5806
```

### BI MySQL protocol with TLS

```bash
HOST=bi.profile-01e.sd-testlab.com
mysql --host="$HOST" --port=5806 --user=admin --password \
  --ssl-mode=REQUIRED -e "status"
```

### Port forwarding

```bash
kubectl -n stardog port-forward svc/stardog-sd-stack 5806:5806
nc -vz -G 5 127.0.0.1 5806
```

### Gateway resources

If you are using Gateway TCPRoute for BI, confirm Gateway objects exist:

```bash
kubectl get gateway,tcproute,httproute -A
```

## Debug logging and crash inspection

### Slow ZooKeeper or server startup

A startup probe protects normal initialization before liveness and readiness checks
begin. `startupProbe.failureThreshold` multiplied by `startupProbe.periodSeconds`
sets the server initialization budget (about five minutes by default). For HA,
the chart automatically adds the full ZooKeeper wait: `waitForStartSeconds`
attempts, with a two-second timeout per endpoint and a one-second pause per attempt.
The startup probe checks `/admin/alive`; after it succeeds, ordinary liveness and
readiness settings apply. Increase the server startup budget for slower storage:

```yaml
startupProbe:
  periodSeconds: 5
  timeoutSeconds: 3
  failureThreshold: 120
```

With the umbrella chart, nest these values under `stardog:`. Shell and safe modes
pass the startup probe so that shell access remains available; their readiness
checks continue to exclude the pod from application traffic.

### Inspect a crash

```yaml
debug:
  sleepOnFailureSeconds: 600
```

### Java SSL diagnostics

Enable Java SSL debug logging:

```yaml
debug:
  javaSsl: true
```

For a pod that should stay available without starting Stardog, use
[shell mode](#open-a-troubleshooting-shell). With the umbrella chart, nest the
`debug` settings above under `stardog:`.

## Pod recovery with shell and safe modes

Edit the start-mode ConfigMap, then restart the affected pod. The container always
runs the same startup wrapper; no custom image or workstation command is needed.

| Mode | Behavior |
| --- | --- |
| `normal` | Start Stardog with its original configuration. This is the default. |
| `shell` | Keep the container alive without starting Stardog; attach Bash with `kubectl exec`. |
| `safe` | Start Stardog with `--safe`, standalone and bound to localhost, with databases offline and SQL disabled. |

Shell and safe modes deliberately remain NotReady so application Services do not
route traffic to the recovery pod. Their liveness probes keep the container alive.
The existing image, license, credentials, PVC and TLS mounts are retained.

The [Stardog safe-mode documentation](https://docs.stardog.com/operating-stardog/server-administration/running-the-server#safe-mode-to-start-the-server)
and [`server start` reference](https://docs.stardog.com/stardog-admin-cli-reference/server/server-start)
are authoritative. Safe mode does not guarantee recovery of corrupted or missing
SST files. Preserve a storage snapshot before repairs and follow Stardog Support's
instructions. Do not delete SST files, lock files or databases to force startup.

### Select the pod and ConfigMap

Upgrade the chart once to install the wrapper. Newly deployed pods start normally.
By default, the ConfigMap is named `<StatefulSet name>-start-mode`. Its name can be
overridden with `startModeConfigMapName`; this changes only the resource name, not
any startup modes. With the umbrella chart, that setting is under `stardog:`.

Set the names for your deployment:

```sh
export NAMESPACE=stardog
export POD=stardog-my-release-0
export START_MODE_CONFIGMAP=stardog-my-release-start-mode
kubectl -n "$NAMESPACE" get configmap "$START_MODE_CONFIGMAP" -o yaml
```

If the ConfigMap name was overridden, discover the actual name from the StatefulSet
instead of assuming it is `stardog-start-mode`:

```sh
export STATEFULSET=stardog-my-release
kubectl -n "$NAMESPACE" get statefulset "$STATEFULSET" \
  -o jsonpath='{.spec.template.spec.volumes[?(@.name=="stardog-recovery-control")].configMap.name}{"\n"}'
```

Use the returned name for `START_MODE_CONFIGMAP`. If it is empty, the StatefulSet
does not have this recovery configuration; upgrade to a chart containing the wrapper.

**One ConfigMap contains a separate entry for each pod.** Each pod reads only
its own entry at startup. Changing one entry does not change the other pods.
For example:

```yaml
data:
  stardog-my-release-0: normal
  stardog-my-release-1: normal
  stardog-my-release-2: normal
```

An absent entry defaults to `normal` unless `STARDOG_START_MODE` was explicitly set
in the container environment. ConfigMap entries take precedence over that variable.
Modes are operational ConfigMap data; there is no `safeMode.enabled` release value.

The mode appears under `data`, above `metadata` in the usual `kubectl edit` view.
To print just the selected pod's configured mode:

```sh
kubectl -n "$NAMESPACE" get configmap "$START_MODE_CONFIGMAP" \
  -o "go-template={{index .data \"$POD\"}}{{printf \"\\n\"}}"
```

This shows the requested mode. It becomes active after the pod restarts; the
container log line `Recovery: mode=...` shows the mode read at startup. Kubernetes'
`Running` status describes the container lifecycle, not the selected Stardog mode.

### Open a troubleshooting shell

1. Stop application traffic and pause automation that can replace or restart pods.
   Suspend server and database backup CronJobs, record their original suspend
   settings, and allow running backup Jobs to finish. These are manual steps;
   editing the ConfigMap does not suspend backup jobs automatically.
2. Edit the ConfigMap and change only the affected pod's entry to `shell`:

   ```sh
   kubectl -n "$NAMESPACE" edit configmap "$START_MODE_CONFIGMAP"
   ```

   For the example pod, the edited data should contain:

   ```yaml
   data:
     stardog-my-release-0: shell
   ```

   Preserve the other pods' entries.

3. Restart that pod. The StatefulSet recreates it using the same data claim:

   ```sh
   kubectl -n "$NAMESPACE" delete pod "$POD"
   ```

4. Once its container is Running, inspect the selected mode and attach Bash:

   ```sh
   kubectl -n "$NAMESPACE" logs "$POD" | grep 'Recovery: mode='
   kubectl -n "$NAMESPACE" exec -it "$POD" -- /bin/bash
   ```

   For multi-container pods, add `-c <Stardog container name>`. Typing `exit` leaves
   Bash but keeps the pod in shell mode. Do not wait for Ready in shell mode; the
   pod deliberately remains NotReady. A single-container shell pod therefore
   normally shows `0/1` in the READY column and `Running` in STATUS.

The wrapper reads the mode only at container startup. Editing the ConfigMap alone
does not stop or switch a running server. A replacement pod retains the selection
because its name is unchanged. It can also enter shell mode when ordinary Stardog
startup fails or waits for ZooKeeper. Image pull, volume and TLS-init failures must
be resolved before the main container can run.

### Start in Stardog safe mode

**Safe mode is not supported in an active HA cluster.** Stop every other Stardog
node, including peers outside this StatefulSet, before using it. For sibling pods,
select `shell` and restart them first. Confirm their wrappers report shell mode.
Do not use `kubectl rollout restart`, which would restart all replicas together.

Change the affected pod's entry to `safe`, then delete that pod as above. For HA or
replica-cluster deployments, also add this explicit acknowledgement:

```yaml
data:
  stardog-my-release-0: safe
  stardog-my-release-0.isolated: "true"
  stardog-my-release-1: shell
  stardog-my-release-2: shell
```

The wrapper refuses clustered safe startup without the affected pod's `.isolated`
entry. This acknowledges that you stopped all peers; the wrapper does not call the
Kubernetes API and cannot verify other servers. Keep every other node stopped
throughout recovery.

Inspect logs to confirm the server started. Its recovery HTTP endpoint binds to
`127.0.0.1`, so administer it using a pod port-forward:

```sh
kubectl -n "$NAMESPACE" port-forward "pod/$POD" 5820:5820
```

Configured TLS remains enabled. If TLS is required, forward the SSL port instead
and connect using a hostname matching the certificate's SANs with a trusted CA.

### Return to normal startup

After validating the repair, change the affected pod's entry to `normal`, remove
its `.isolated` entry if present, and delete the pod again:

```sh
kubectl -n "$NAMESPACE" edit configmap "$START_MODE_CONFIGMAP"
kubectl -n "$NAMESPACE" delete pod "$POD"
kubectl -n "$NAMESPACE" get pods -w
```

Wait for the replacement pod to appear and become Ready, then end the watch.
For a single-container pod, expect `1/1` in READY and `Running` in STATUS. Confirm
its log contains `Recovery: mode=normal`.

Normal startup regenerates the original properties and removes recovery overrides.
For HA, return the recovered node to normal first, then restart peers only as the
product recovery/rejoin procedure permits. Restore the original backup suspend
settings and resume clients and automation after validation.

The chart preserves existing ConfigMap entries during Helm upgrades; editing modes
does not trigger an automatic StatefulSet rollout. Every container restart reads
the current selection, so restore `normal` explicitly after maintenance. Keep
GitOps from overwriting these operational entries during recovery. Changing modes
does not undo on-disk repairs or restore a snapshot.

## Related troubleshooting

Keep feature-specific diagnostics with their configuration guides:

- [Replica cluster troubleshooting](../../docs/replica-cluster.md#troubleshooting)
- [Azure Key Vault and CSI troubleshooting](../../docs/secret-management-keyvault.md#troubleshooting)
- [Voicebox Bites troubleshooting](../voicebox/README.md#bites-service-troubleshooting)
- [Generic Kubernetes logs, events and shell commands](../../KUBECTL_QUICK_REFERENCE.md#4-troubleshooting-and-logs)
