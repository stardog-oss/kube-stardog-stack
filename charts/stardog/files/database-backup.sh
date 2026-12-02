#!/usr/bin/env bash
# Shared database selection and execution. Provider-specific URL checks stay here;
# credential injection belongs in the CronJob template.
{ set +x; } 2>/dev/null
set -euo pipefail

case "${BACKUP_PROVIDER}" in
  azure)
    # Alternative Azure hosts/schemes also need backup.azure.host/scheme on the server.
    if [[ ! "${BACKUP_URL}" =~ ^https?://[^/?[:space:]]+/[^?[:space:]]+\?.+ ]] || [[ "${BACKUP_URL}" =~ [[:space:]] ]]; then
      echo "Azure database backup requires a full Blob URL with a SAS token." >&2
      exit 1
    fi
    ;;
  *)
    echo "Unsupported database backup provider." >&2
    exit 1
    ;;
esac

# Azure's writer rejects existing blobs. Every pod attempt needs its own prefix,
# including retries and different schedules backing up the same database.
if [[ ! "${BACKUP_RUN_ID}" =~ ^[a-z0-9]([-a-z0-9]*[a-z0-9])?$ ]]; then
  echo "Invalid database backup run identifier." >&2
  exit 1
fi
url_path=${BACKUP_URL%%\?*}
url_query=${BACKUP_URL#*\?}
BACKUP_URL="${url_path%/}/${BACKUP_RUN_ID}?${url_query}"
echo "Database backup run ${BACKUP_RUN_ID}"

admin() {
  /opt/stardog/bin/stardog-admin --server "${STARDOG_HOST}" db "$1" \
    -u "${STARDOG_USERNAME}" -p "${STARDOG_PASSWORD}" "${@:2}"
}

databases=${BACKUP_DATABASES:-}
if [[ -z "${databases}" ]]; then
  # db list emits the documented one-column table. Keep its exit status separate
  # from parsing so authentication/connection failures cannot look like success.
  if ! listing=$(admin list 2>/dev/null); then
    echo "Unable to list databases for backup." >&2
    exit 1
  fi
  if ! databases=$(printf '%s\n' "${listing}" | awk -F '|' '
    /^\|/ {
      name=$2
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", name)
      if (!header) {
        if (name != "Databases") exit 1
        header=1
        next
      }
      if (NF != 3 || name !~ /^[A-Za-z][A-Za-z0-9_-]*$/) exit 1
      print name
    }
    END { if (!header) exit 1 }
  '); then
    echo "Unable to parse the database list; no backups were attempted." >&2
    exit 1
  fi
fi

if [[ -z "${databases}" ]]; then
  echo "No visible databases to back up; check the backup user's permissions." >&2
  exit 1
fi

failed=0
while IFS= read -r database; do
  if [[ ! "${database}" =~ ^[A-Za-z][A-Za-z0-9_-]*$ ]]; then
    echo "Invalid database name; stopping backups." >&2
    exit 1
  fi
  echo "Backing up database ${database}"
  # Stardog may include the destination URL in its output. Do not forward output
  # containing a SAS token to pod logs; report database and status instead.
  if admin backup --to "${BACKUP_URL}" -- "${database}" >/dev/null 2>&1; then
    echo "Database ${database} backed up successfully"
  else
    echo "Database ${database} backup failed; check Stardog server logs." >&2
    failed=1
  fi
done <<< "${databases}"
exit "${failed}"
