#!/bin/bash
# Sourced by the fixed container command after defining stardog_start().
# No Kubernetes API access or additional image dependencies are required.
recovery_main() {
  set +x
  set -m # Give the server and its descendants a separate process group.
  local root=${STARDOG_RECOVERY_STATE_DIR:-/var/run/stardog-recovery}
  local control=${STARDOG_RECOVERY_CONTROL:-/etc/stardog-start-mode/${NODE_NAME}}
  local child='' request='' mode phase rc stopping=0
  mkdir -p "$root"

  recovery_state() {
    printf '%s|%s|%s|%s\n' "$request" "$mode" "$1" "${child:-}" > "$root/state.tmp"
    mv "$root/state.tmp" "$root/state"
  }
  recovery_stop() {
    [[ -n $child ]] || return 0
    recovery_state stopping
    # Signal the entire group, including the Java process, not just its shell.
    kill -TERM -- "-$child" 2>/dev/null || true
    local deadline=$((SECONDS + ${STARDOG_RECOVERY_STOP_SECONDS:-240}))
    while kill -0 -- "-$child" 2>/dev/null; do
      if (( SECONDS >= deadline )); then
        kill -KILL -- "-$child" 2>/dev/null || true
      fi
      sleep 0.2
    done
    wait "$child" 2>/dev/null || true
    child=''
  }
  # Read once. ConfigMap edits take effect only after a container/pod restart.
  request=$(cat "$control" 2>/dev/null) || request=''
  request=${request:-${STARDOG_START_MODE:-normal}}
  mode=$request
  phase=running
  case "$mode" in
    normal|shell) ;;
    safe)
      if [[ ${STARDOG_RECOVERY_CLUSTERED:-false} == true && $(cat "$control.isolated" 2>/dev/null) != true ]]; then
        phase=blocked
        echo "Recovery: safe mode requires all peers stopped and ${NODE_NAME:-pod}.isolated=true in the start-mode ConfigMap." >&2
      fi
      ;;
    *) mode=invalid; phase=blocked; echo "Recovery: invalid start mode; use normal, shell or safe." >&2 ;;
  esac
  trap 'stopping=1' TERM INT
  recovery_state "$phase"
  echo "Recovery: mode=$mode phase=$phase"
  if [[ $phase == running && $mode != shell ]]; then
    if [[ $mode == safe ]]; then
      STARDOG_RECOVERY_ACTIVE_MODE=safe stardog_start --safe --bind 127.0.0.1 &
    else
      STARDOG_RECOVERY_ACTIVE_MODE=normal stardog_start &
    fi
    child=$!
    recovery_state running
  fi
  while (( ! stopping )); do
    if [[ -n $child ]] && ! kill -0 "$child" 2>/dev/null; then
      rc=0
      wait "$child" || rc=$?
      recovery_stop
      recovery_state failed
      echo "Recovery: Stardog exited (code $rc). Edit the start-mode ConfigMap and restart the pod to change mode."
      # Preserve normal restart behavior. In recovery, keep shell access available.
      if [[ $mode == normal ]]; then
        trap - TERM INT
        return "$rc"
      fi
    fi
    sleep "${STARDOG_RECOVERY_POLL_SECONDS:-1}" &
    wait $! || true
  done
  recovery_stop
  trap - TERM INT
}
