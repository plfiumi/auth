#!/usr/bin/env bash
# Installs automated scheduling (systemd timers by default, or legacy cron)
# and logrotate configuration on Ubuntu/Debian.
# Usage: sudo ./scripts/install-automation.sh [--mode systemd|cron] [--with-dr-drill] [--auto-update] [--dry-run]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_common.sh
source "${SCRIPT_DIR}/_common.sh"

DRY_RUN=false
MODE="systemd"
WITH_DR_DRILL=false
AUTO_UPDATE=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run)
      DRY_RUN=true
      shift
      ;;
    --mode)
      MODE="${2:?--mode requires 'systemd' or 'cron'}"
      shift 2
      ;;
    --with-dr-drill)
      WITH_DR_DRILL=true
      shift
      ;;
    --auto-update)
      AUTO_UPDATE=true
      shift
      ;;
    -h|--help)
      cat <<EOF
Usage: $0 [OPTIONS]
  --mode systemd|cron   Scheduling backend (default: systemd; captures output in journald
                        and sends OnFailure webhook alerts).
  --with-dr-drill       Also schedule a monthly restore drill (test-restore.sh).
  --auto-update         Run unattended 'update.sh --auto' weekly instead of safe
                        advisory-only 'update.sh --check' (AUD-011).
  --dry-run             Preview generated configuration files without writing them.
EOF
      exit 0
      ;;
    *)
      die "Unknown argument: $1"
      ;;
  esac
done

UPDATE_FLAG="--check"
UPDATE_DESC="eWapp Identity weekly ZITADEL/Traefik update advisory check"
if [[ "${AUTO_UPDATE}" == "true" ]]; then
  UPDATE_FLAG="--auto"
  UPDATE_DESC="eWapp Identity weekly unattended ZITADEL minor/patch upgrade"
fi

[[ "${MODE}" == "systemd" || "${MODE}" == "cron" ]] || die "Invalid --mode '${MODE}'. Expected 'systemd' or 'cron'."

LOGROTATE_FILE="/etc/logrotate.d/ewapp-identity"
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

install_systemd() {
  local unit_dir="/etc/systemd/system"

  local notify_service
  notify_service=$(cat <<EOF
[Unit]
Description=eWapp Identity failure webhook notifier for %i

[Service]
Type=oneshot
WorkingDirectory=${PROJECT_DIR}
ExecStart=/bin/bash -c 'source "${PROJECT_DIR}/scripts/_common.sh" && send_alert "ERROR" "Systemd unit %i failed on \$(hostname -f 2>/dev/null || hostname). Inspect with: journalctl -u %i -n 50"'
EOF
)

  local backup_service
  backup_service=$(cat <<EOF
[Unit]
Description=eWapp Identity daily verified PostgreSQL backup
OnFailure=ewapp-identity-notify-failure@%n.service
After=docker.service
Requires=docker.service

[Service]
Type=oneshot
WorkingDirectory=${PROJECT_DIR}
ExecStart=${PROJECT_DIR}/scripts/backup.sh --tag daily
EOF
)

  local backup_timer
  backup_timer=$(cat <<EOF
[Unit]
Description=Run eWapp Identity backup daily at 02:30 UTC

[Timer]
OnCalendar=*-*-* 02:30:00 UTC
RandomizedDelaySec=5m
Persistent=true

[Install]
WantedBy=timers.target
EOF
)

  local update_service
  update_service=$(cat <<EOF
[Unit]
Description=${UPDATE_DESC}
OnFailure=ewapp-identity-notify-failure@%n.service
After=docker.service network-online.target
Wants=network-online.target
Requires=docker.service

[Service]
Type=oneshot
WorkingDirectory=${PROJECT_DIR}
ExecStart=${PROJECT_DIR}/scripts/update.sh ${UPDATE_FLAG}
EOF
)

  local update_timer
  update_timer=$(cat <<EOF
[Unit]
Description=Run eWapp Identity ZITADEL update weekly on Sunday at 03:30 UTC

[Timer]
OnCalendar=Sun *-*-* 03:30:00 UTC
Persistent=true

[Install]
WantedBy=timers.target
EOF
)

  local maintain_service
  maintain_service=$(cat <<EOF
[Unit]
Description=eWapp Identity weekly maintenance
OnFailure=ewapp-identity-notify-failure@%n.service
After=docker.service
Requires=docker.service

[Service]
Type=oneshot
WorkingDirectory=${PROJECT_DIR}
ExecStart=${PROJECT_DIR}/scripts/maintain.sh
EOF
)

  local maintain_timer
  maintain_timer=$(cat <<EOF
[Unit]
Description=Run eWapp Identity maintenance weekly on Sunday at 04:30 UTC

[Timer]
OnCalendar=Sun *-*-* 04:30:00 UTC
Persistent=true

[Install]
WantedBy=timers.target
EOF
)

  local drill_service
  drill_service=$(cat <<EOF
[Unit]
Description=eWapp Identity monthly DR restore drill
OnFailure=ewapp-identity-notify-failure@%n.service
After=docker.service
Requires=docker.service

[Service]
Type=oneshot
WorkingDirectory=${PROJECT_DIR}
ExecStart=${PROJECT_DIR}/scripts/test-restore.sh
EOF
)

  local drill_timer
  drill_timer=$(cat <<EOF
[Unit]
Description=Run eWapp Identity DR restore drill on the 1st of each month at 05:00 UTC

[Timer]
OnCalendar=*-*-01 05:00:00 UTC
Persistent=true

[Install]
WantedBy=timers.target
EOF
)

  if [[ "${DRY_RUN}" == "true" ]]; then
    echo "=== ${unit_dir}/ewapp-identity-notify-failure@.service ==="
    printf '%s\n\n' "${notify_service}"
    echo "=== ${unit_dir}/ewapp-identity-backup.service ==="
    printf '%s\n\n' "${backup_service}"
    echo "=== ${unit_dir}/ewapp-identity-backup.timer ==="
    printf '%s\n\n' "${backup_timer}"
    echo "=== ${unit_dir}/ewapp-identity-update.service ==="
    printf '%s\n\n' "${update_service}"
    echo "=== ${unit_dir}/ewapp-identity-update.timer ==="
    printf '%s\n\n' "${update_timer}"
    echo "=== ${unit_dir}/ewapp-identity-maintain.service ==="
    printf '%s\n\n' "${maintain_service}"
    echo "=== ${unit_dir}/ewapp-identity-maintain.timer ==="
    printf '%s\n\n' "${maintain_timer}"
    if [[ "${WITH_DR_DRILL}" == "true" ]]; then
      echo "=== ${unit_dir}/ewapp-identity-dr-drill.service ==="
      printf '%s\n\n' "${drill_service}"
      echo "=== ${unit_dir}/ewapp-identity-dr-drill.timer ==="
      printf '%s\n\n' "${drill_timer}"
    fi
    echo "=== ${LOGROTATE_FILE} ==="
    printf '%s\n' "${LOGROTATE_CONTENT}"
    return 0
  fi

  command -v systemctl >/dev/null 2>&1 || die "'systemctl' not found; re-run with --mode cron."

  printf '%s\n' "${notify_service}" > "${unit_dir}/ewapp-identity-notify-failure@.service"
  printf '%s\n' "${backup_service}" > "${unit_dir}/ewapp-identity-backup.service"
  printf '%s\n' "${backup_timer}" > "${unit_dir}/ewapp-identity-backup.timer"
  printf '%s\n' "${update_service}" > "${unit_dir}/ewapp-identity-update.service"
  printf '%s\n' "${update_timer}" > "${unit_dir}/ewapp-identity-update.timer"
  printf '%s\n' "${maintain_service}" > "${unit_dir}/ewapp-identity-maintain.service"
  printf '%s\n' "${maintain_timer}" > "${unit_dir}/ewapp-identity-maintain.timer"
  chmod 644 "${unit_dir}"/ewapp-identity-*.service "${unit_dir}"/ewapp-identity-*.timer

  local -a timers=(
    ewapp-identity-backup.timer
    ewapp-identity-update.timer
    ewapp-identity-maintain.timer
  )

  if [[ "${WITH_DR_DRILL}" == "true" ]]; then
    printf '%s\n' "${drill_service}" > "${unit_dir}/ewapp-identity-dr-drill.service"
    printf '%s\n' "${drill_timer}" > "${unit_dir}/ewapp-identity-dr-drill.timer"
    chmod 644 "${unit_dir}/ewapp-identity-dr-drill.service" "${unit_dir}/ewapp-identity-dr-drill.timer"
    timers+=(ewapp-identity-dr-drill.timer)
  fi

  printf '%s\n' "${LOGROTATE_CONTENT}" > "${LOGROTATE_FILE}"
  chmod 644 "${LOGROTATE_FILE}"

  systemctl daemon-reload
  systemctl enable --now "${timers[@]}"

  # Remove legacy cron file if switching from cron to systemd so jobs don't run twice
  if [[ -f /etc/cron.d/ewapp-identity ]]; then
    rm -f /etc/cron.d/ewapp-identity
    log "INFO" "Removed legacy /etc/cron.d/ewapp-identity to avoid duplicate runs."
  fi

  log "INFO" "Installed systemd timers (${timers[*]}) and ${LOGROTATE_FILE}."
}

install_cron() {
  local cron_file="/etc/cron.d/ewapp-identity"
  local cron_err="${OPS_LOG_DIR}/cron-stderr.log"
  local drill_line=""
  if [[ "${WITH_DR_DRILL}" == "true" ]]; then
    drill_line=$'\n# Monthly DR restore drill on the 1st at 05:00 UTC\n0 5 1 * * root "'"${PROJECT_DIR}"'/scripts/test-restore.sh" >>"'"${cron_err}"'" 2>&1'
  fi

  local cron_content
  cron_content=$(cat <<EOF
# Managed by ewapp-identity/scripts/install-automation.sh
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# Daily verified PostgreSQL backup at 02:30 UTC
30 2 * * * root "${PROJECT_DIR}/scripts/backup.sh" --tag daily >/dev/null 2>>"${cron_err}"

# Weekly ZITADEL update (${UPDATE_FLAG}) on Sunday at 03:30 UTC
30 3 * * 0 root "${PROJECT_DIR}/scripts/update.sh" ${UPDATE_FLAG} >/dev/null 2>>"${cron_err}"

# Weekly maintenance (VACUUM ANALYZE, scoped image prune, log rotation, disk check) on Sunday at 04:30 UTC
30 4 * * 0 root "${PROJECT_DIR}/scripts/maintain.sh" >/dev/null 2>>"${cron_err}"${drill_line}
EOF
)

  if [[ "${DRY_RUN}" == "true" ]]; then
    echo "=== ${cron_file} ==="
    printf '%s\n\n' "${cron_content}"
    echo "=== ${LOGROTATE_FILE} ==="
    printf '%s\n' "${LOGROTATE_CONTENT}"
    return 0
  fi

  printf '%s\n' "${cron_content}" > "${cron_file}"
  chmod 644 "${cron_file}"

  printf '%s\n' "${LOGROTATE_CONTENT}" > "${LOGROTATE_FILE}"
  chmod 644 "${LOGROTATE_FILE}"

  log "INFO" "Installed cron automation: ${cron_file} and ${LOGROTATE_FILE}"
}

if [[ "${DRY_RUN}" != "true" ]]; then
  if [[ "${EUID}" -ne 0 ]]; then
    die "Run as root (e.g. sudo $0) to install automation, or pass --dry-run."
  fi
  chmod +x "${PROJECT_DIR}/scripts/"*.sh
fi

if [[ "${MODE}" == "systemd" ]]; then
  install_systemd
else
  install_cron
fi
