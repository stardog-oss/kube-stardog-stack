#!/bin/bash
set -eu
root=${STARDOG_RECOVERY_STATE_DIR:-/var/run/stardog-recovery}
IFS='|' read -r request mode phase child < "$root/state"
# Recovery deliberately stays outside application Service endpoints. Liveness
# checks the supervisor rather than requiring a server in shell/blocked mode.
if [[ $mode != normal || $phase == stopping ]]; then
  case ${1:-} in
    startup|liveness) exit 0 ;;
    *) exit 1 ;;
  esac
fi
[[ $phase == running && -n $child ]] || exit 1
kill -0 "$child" 2>/dev/null || exit 1
path=/admin/alive
[[ ${1:-} != readiness ]] || path=/admin/healthcheck
if [[ ${STARDOG_RECOVERY_TLS_REQUIRED:-false} == true ]]; then
  # Kubernetes HTTPS probes also skip certificate verification. This is a local
  # health check only; CLI connections keep their configured certificate trust.
  exec curl --insecure --fail --silent --output /dev/null --max-time "${STARDOG_RECOVERY_PROBE_SECONDS:-${2:-1}}" "https://127.0.0.1:${SSLPORT}${path}"
fi
exec curl --fail --silent --output /dev/null --max-time "${STARDOG_RECOVERY_PROBE_SECONDS:-${2:-1}}" "http://127.0.0.1:${PORT}${path}"
