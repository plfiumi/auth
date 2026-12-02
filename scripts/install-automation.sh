#!/usr/bin/env bash
# Installs automated cron jobs and logrotate configuration on Ubuntu/Debian.
# Usage: sudo ./scripts/install-automation.sh [--dry-run]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_common.sh
source "${SCRIPT_DIR}/_common.sh"

DRY_RUN=false
if [[ "${1:-}" == "--dry-run" ]]; then
  DRY_RUN=true
elif [[ -n "${1:-}" ]]; then
  die "Unknown argument: $1"
fi

CRON_FILE="/etc/cron.d/ewapp-identity"
LOGROTATE_FILE="/etc/logrotate.d/ewapp-identity"

CRON_CONTENT=$(cat <<EOF
# Managed by ewapp-identity/scripts/install-automation.sh
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# Daily verified PostgreSQL backup at 02:30 UTC
30 2 * * * root "${PROJECT_DIR}/scripts/backup.sh" --tag daily >/dev/null 2>&1

# Weekly ZITADEL update check & minor/patch upgrade on Sunday at 03:30 UTC
30 3 * * 0 root "${PROJECT_DIR}/scripts/update.sh" --auto >/dev/null 2>&1

# Weekly maintenance (VACUUM ANALYZE, image prune, log rotation, disk check) on Sunday at 04:30 UTC
30 4 * * 0 root "${PROJECT_DIR}/scripts/maintain.sh" >/dev/null 2>&1
EOF
)

LOGROTATE_CONTENT=$(cat <<EOF
${OPS_LOG_DIR}/*.log {
    weekly
    rotate 12
    compress
    delaycompress
    missingok
    notifempty
    copytruncate
}
EOF
)

if [[ "${DRY_RUN}" == "true" ]]; then
  echo "=== ${CRON_FILE} ==="
  printf '%s\n\n' "${CRON_CONTENT}"
  echo "=== ${LOGROTATE_FILE} ==="
  printf '%s\n' "${LOGROTATE_CONTENT}"
  exit 0
fi

if [[ "${EUID}" -ne 0 ]]; then
  die "Run as root (e.g. sudo $0) to install ${CRON_FILE} and ${LOGROTATE_FILE}, or pass --dry-run."
fi

chmod +x "${PROJECT_DIR}/scripts/"*.sh

printf '%s\n' "${CRON_CONTENT}" > "${CRON_FILE}"
chmod 644 "${CRON_FILE}"

printf '%s\n' "${LOGROTATE_CONTENT}" > "${LOGROTATE_FILE}"
chmod 644 "${LOGROTATE_FILE}"

log "INFO" "Installed automation: ${CRON_FILE} and ${LOGROTATE_FILE}"
