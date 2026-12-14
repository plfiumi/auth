#!/usr/bin/env bash
# Automated Disaster Recovery (DR) restore drill for eWapp Identity Platform.
# Spins up an isolated, ephemeral PostgreSQL container, restores the latest (or given)
# backup, verifies schema/tables, and tears down cleanly without touching production.
# Usage: ./scripts/test-restore.sh [--identity <age-key>] [path/to/backup.dump[.age]]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_common.sh
source "${SCRIPT_DIR}/_common.sh"

AGE_IDENTITY="${BACKUP_AGE_IDENTITY_FILE}"
BACKUP_FILE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --identity)
      AGE_IDENTITY="${2:?--identity requires a path to an age private key file}"
      shift 2
      ;;
    -h|--help)
      cat <<EOF
Usage: $0 [--identity <age-key-file>] [backup_file.dump[.age]]
  If no backup file is specified, selects the newest dump in BACKUP_DIR (${BACKUP_DIR}).
EOF
      exit 0
      ;;
    *)
      if [[ -z "${BACKUP_FILE}" ]]; then
        BACKUP_FILE="$1"
        shift
      else
        die "Unexpected argument: $1"
      fi
      ;;
  esac
done

require_docker_access

if [[ -z "${BACKUP_FILE}" ]]; then
  [[ -d "${BACKUP_DIR}" ]] || die "Backup directory not found: ${BACKUP_DIR}"
  BACKUP_FILE="$(
    find "${BACKUP_DIR}" -maxdepth 1 -type f \
      \( -name 'zitadel_*.dump' -o -name 'zitadel_*.dump.age' \) \
      -printf '%T@ %p\n' 2>/dev/null \
      | sort -rn | head -n1 | cut -d' ' -f2-
  )"
  [[ -n "${BACKUP_FILE}" ]] || die "No backup files found in ${BACKUP_DIR}."
fi

[[ -f "${BACKUP_FILE}" ]] || die "Backup file not found: ${BACKUP_FILE}"
[[ -s "${BACKUP_FILE}" ]] || die "Backup file is empty: ${BACKUP_FILE}"

DRILL_CONTAINER="ewapp-restore-drill-$$"
DECRYPTED_TMP=""

cleanup() {
  docker rm -f "${DRILL_CONTAINER}" >/dev/null 2>&1 || true
  if [[ -n "${DECRYPTED_TMP}" && -f "${DECRYPTED_TMP}" ]]; then
    rm -f "${DECRYPTED_TMP}"
  fi
}
trap cleanup EXIT

log "INFO" "Starting DR restore drill for ${BACKUP_FILE}..."

META_FILE="${BACKUP_FILE}.meta"
if [[ -f "${META_FILE}" ]]; then
  expected_sha="$(meta_get "${META_FILE}" "sha256")"
  if [[ -n "${expected_sha}" ]]; then
    actual_sha="$(sha256_file "${BACKUP_FILE}")"
    [[ "${actual_sha}" == "${expected_sha}" ]] \
      || die "DR drill failed: SHA-256 mismatch on ${BACKUP_FILE}."
    log "INFO" "DR drill: archive SHA-256 verified."
  fi
fi

RESTORE_SOURCE="${BACKUP_FILE}"
if [[ "${BACKUP_FILE}" == *.age ]]; then
  command -v age >/dev/null 2>&1 || die "DR drill failed: backup is encrypted but 'age' is not installed."
  if [[ -z "${AGE_IDENTITY}" || ! -f "${AGE_IDENTITY}" ]]; then
    die "DR drill failed: backup is age-encrypted; provide --identity <key> or set BACKUP_AGE_IDENTITY_FILE."
  fi
  umask 077
  DECRYPTED_TMP="$(mktemp "${TMPDIR:-/tmp}/ewapp-drill.XXXXXX.dump")"
  chmod 600 "${DECRYPTED_TMP}"
  age -d -i "${AGE_IDENTITY}" -o "${DECRYPTED_TMP}" "${BACKUP_FILE}" \
    || die "DR drill failed: unable to decrypt ${BACKUP_FILE}."
  RESTORE_SOURCE="${DECRYPTED_TMP}"
fi

DRILL_DB="${POSTGRES_DB:-zitadel}"
DRILL_USER="postgres"
DRILL_PASS="drill_ephemeral_pass_$$"

log "INFO" "Launching isolated ephemeral PostgreSQL container (${POSTGRES_IMAGE}, mem_limit=${DRILL_POSTGRES_MEM_LIMIT:-96m})..."
docker run -d --rm \
  --name "${DRILL_CONTAINER}" \
  --network none \
  --memory "${DRILL_POSTGRES_MEM_LIMIT:-96m}" \
  --shm-size 32m \
  --security-opt no-new-privileges:true \
  -e "POSTGRES_USER=${DRILL_USER}" \
  -e "POSTGRES_PASSWORD=${DRILL_PASS}" \
  -e "POSTGRES_DB=${DRILL_DB}" \
  "${POSTGRES_IMAGE}" \
  postgres -c shared_buffers=16MB -c work_mem=2MB -c maintenance_work_mem=16MB -c max_connections=10 >/dev/null

ready=false
for _ in $(seq 1 45); do
  # Check TCP (-h 127.0.0.1) so we only proceed AFTER postgres finishes its
  # temporary Unix-socket-only initdb phase and restarts the real server.
  if docker exec "${DRILL_CONTAINER}" pg_isready -h 127.0.0.1 -U "${DRILL_USER}" -d "${DRILL_DB}" >/dev/null 2>&1 \
    && docker exec "${DRILL_CONTAINER}" psql -h 127.0.0.1 -U "${DRILL_USER}" -d "${DRILL_DB}" -c "SELECT 1" >/dev/null 2>&1; then
    ready=true
    break
  fi
  sleep 1
done
[[ "${ready}" == "true" ]] || die "DR drill failed: ephemeral PostgreSQL did not become ready in time."

log "INFO" "Restoring dump into ephemeral database '${DRILL_DB}'..."
docker exec -i "${DRILL_CONTAINER}" pg_restore \
  -h 127.0.0.1 -U "${DRILL_USER}" -d "${DRILL_DB}" --no-owner --no-privileges --exit-on-error \
  < "${RESTORE_SOURCE}" \
  || die "DR drill failed: pg_restore returned an error for ${BACKUP_FILE}."

table_count="$(
  docker exec "${DRILL_CONTAINER}" psql -U "${DRILL_USER}" -d "${DRILL_DB}" -tAc \
    "SELECT count(*) FROM information_schema.tables WHERE table_schema NOT IN ('pg_catalog', 'information_schema');" \
    | tr -d '[:space:]'
)"

if [[ ! "${table_count}" =~ ^[0-9]+$ ]] || (( table_count == 0 )); then
  die "DR drill failed: restored database contains 0 user tables."
fi

event_count="$(
  docker exec "${DRILL_CONTAINER}" psql -U "${DRILL_USER}" -d "${DRILL_DB}" -tAc \
    "SELECT CASE WHEN to_regclass('eventstore.events2') IS NOT NULL THEN (SELECT count(*) FROM eventstore.events2) ELSE -1 END;" \
    2>/dev/null | tr -d '[:space:]' || echo "-1"
)"

if [[ "${event_count}" =~ ^[0-9]+$ ]]; then
  log "INFO" "DR restore drill PASSED for ${BACKUP_FILE} (tables=${table_count}, eventstore.events2=${event_count})."
else
  log "INFO" "DR restore drill PASSED for ${BACKUP_FILE} (tables=${table_count})."
fi
