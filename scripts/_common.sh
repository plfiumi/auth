#!/usr/bin/env bash
# Shared helpers for ewapp-identity operational scripts.
set -euo pipefail

# shellcheck disable=SC2034
SCRIPTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "${SCRIPTS_DIR}/.." && pwd)"
ENV_FILE="${PROJECT_DIR}/.env"
# shellcheck disable=SC2034
COMPOSE_FILE_DEFAULT="${PROJECT_DIR}/docker-compose.yml"

if [[ ! -f "${ENV_FILE}" ]]; then
  echo "[ERROR] Missing ${ENV_FILE}. Copy .env.example to .env and configure secrets first." >&2
  exit 1
fi

load_env_file() {
  local line key val
  while IFS= read -r line || [[ -n "${line}" ]]; do
    line="${line%$'\r'}"
    [[ -z "${line}" || "${line}" =~ ^[[:space:]]*# ]] && continue
    [[ "${line}" == export\ * ]] && line="${line#export }"
    if [[ "${line}" =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
      key="${BASH_REMATCH[1]}"
      val="${BASH_REMATCH[2]}"
      if [[ "${val}" =~ ^\"(.*)\"$ ]]; then
        val="${BASH_REMATCH[1]}"
      elif [[ "${val}" =~ ^\'(.*)\'$ ]]; then
        val="${BASH_REMATCH[1]}"
      fi
      export "${key}=${val}"
    fi
  done < "${ENV_FILE}"
}

load_env_file

# shellcheck disable=SC2034
RESOURCE_PROFILE="${RESOURCE_PROFILE:-a}"
# shellcheck disable=SC2034
BACKUP_DIR="${BACKUP_DIR:-/opt/ewapp-identity/backups}"
# shellcheck disable=SC2034
BACKUP_RETENTION_DAYS="${BACKUP_RETENTION_DAYS:-7}"
# shellcheck disable=SC2034
BACKUP_MIN_KEEP="${BACKUP_MIN_KEEP:-5}"
# shellcheck disable=SC2034
PRE_UPDATE_BACKUP_RETENTION_DAYS="${PRE_UPDATE_BACKUP_RETENTION_DAYS:-30}"
# shellcheck disable=SC2034
BACKUP_RCLONE_REMOTE="${BACKUP_RCLONE_REMOTE:-}"
# shellcheck disable=SC2034
BACKUP_AGE_RECIPIENT="${BACKUP_AGE_RECIPIENT:-}"
# shellcheck disable=SC2034
BACKUP_AGE_IDENTITY_FILE="${BACKUP_AGE_IDENTITY_FILE:-}"
# shellcheck disable=SC2034
BACKUP_ENCRYPTION_REQUIRED="${BACKUP_ENCRYPTION_REQUIRED:-false}"
OPS_LOG_DIR="${OPS_LOG_DIR:-/var/log/ewapp-identity}"
OPS_LOG_MAX_BYTES="${OPS_LOG_MAX_BYTES:-10485760}"
OPS_LOG_KEEP="${OPS_LOG_KEEP:-10}"
# shellcheck disable=SC2034
DOCKER_PRUNE_UNTIL="${DOCKER_PRUNE_UNTIL:-168h}"
# shellcheck disable=SC2034
DOCKER_PRUNE_SCOPE="${DOCKER_PRUNE_SCOPE:-project}"
# shellcheck disable=SC2034
DISK_WARN_PERCENT="${DISK_WARN_PERCENT:-85}"
# shellcheck disable=SC2034
AUTO_UPDATE_ALLOW_MAJOR="${AUTO_UPDATE_ALLOW_MAJOR:-false}"
# shellcheck disable=SC2034
AUTO_ROLLBACK_ON_FAILURE="${AUTO_ROLLBACK_ON_FAILURE:-true}"
ALERT_WEBHOOK_URL="${ALERT_WEBHOOK_URL:-}"
# shellcheck disable=SC2034
GITHUB_TOKEN="${GITHUB_TOKEN:-}"
# shellcheck disable=SC2034
SMOKE_TEST_TIMEOUT="${SMOKE_TEST_TIMEOUT:-15}"
# shellcheck disable=SC2034
DRILL_POSTGRES_MEM_LIMIT="${DRILL_POSTGRES_MEM_LIMIT:-96m}"

# Ensure log directory is writable; fall back to project-local ./logs if not running as root.
if ! mkdir -p "${OPS_LOG_DIR}" 2>/dev/null || [[ ! -w "${OPS_LOG_DIR}" ]]; then
  OPS_LOG_DIR="${PROJECT_DIR}/logs"
  mkdir -p "${OPS_LOG_DIR}"
fi
OPS_LOG_FILE="${OPS_LOG_DIR}/ewapp-identity.log"

log() {
  local level="${1:-INFO}"
  shift
  local msg
  msg="$(date -u '+%Y-%m-%dT%H:%M:%SZ') [${level}] $*"
  printf '%s\n' "${msg}"
  printf '%s\n' "${msg}" >> "${OPS_LOG_FILE}" 2>/dev/null || true
}

die() {
  log "ERROR" "$*"
  send_alert "ERROR" "$*"
  exit 1
}

normalize_profile_name() {
  local raw="${1:-a}"
  raw="${raw,,}"
  case "${raw}" in
    a|profile-a|tuned|tuned-core)
      printf 'a\n'
      ;;
    b|profile-b|lean|lean-stack)
      printf 'b\n'
      ;;
    c|profile-c|zero|zero-moment|minimal|ultra-minimal)
      printf 'c\n'
      ;;
    baseline|full|current|d|profile-d|enterprise)
      printf 'baseline\n'
      ;;
    *)
      return 1
      ;;
  esac
}

active_profile() {
  local normalized
  if normalized="$(normalize_profile_name "${RESOURCE_PROFILE:-a}" 2>/dev/null)"; then
    printf '%s\n' "${normalized}"
  else
    printf 'a\n'
  fi
}

profile_title() {
  case "${1:-a}" in
    a)        printf 'Profile A — Tuned Core (Balanced Low-RAM, 5 containers)\n' ;;
    b)        printf 'Profile B — Lean Stack (No Traefik/Mail Sidecars, 3 containers)\n' ;;
    c)        printf 'Profile C — Zero-Moment Ultra-Minimal (Built-in Login V1, 2 containers)\n' ;;
    baseline) printf 'Profile Baseline — Full Enterprise + Observability (9 containers)\n' ;;
    *)        printf 'Unknown Profile (%s)\n' "${1:-unknown}" ;;
  esac
}

profile_ceiling_mb() {
  case "${1:-a}" in
    a)        printf '764\n' ;;
    b)        printf '652\n' ;;
    c)        printf '400\n' ;;
    baseline) printf '3776\n' ;;
    *)        printf '0\n' ;;
  esac
}

profile_rss_range() {
  case "${1:-a}" in
    a)        printf '~360–470 MB\n' ;;
    b)        printf '~280–370 MB\n' ;;
    c)        printf '~185–250 MB\n' ;;
    baseline) printf '~1,050–1,650 MB\n' ;;
    *)        printf 'unknown\n' ;;
  esac
}

profile_expected_services() {
  case "${1:-a}" in
    a)
      printf 'postgres mail-relay zitadel-api zitadel-login proxy\n'
      ;;
    b)
      printf 'postgres zitadel-api zitadel-login\n'
      ;;
    c)
      printf 'postgres zitadel-api\n'
      ;;
    baseline)
      printf 'postgres mail-relay zitadel-api zitadel-login proxy postgres-exporter blackbox-exporter alertmanager prometheus\n'
      ;;
    *)
      printf 'postgres mail-relay zitadel-api zitadel-login proxy\n'
      ;;
  esac
}

profile_has_service() {
  local prof="$1"
  local needle="$2"
  local -a svcs=()
  local svc
  read -r -a svcs <<< "$(profile_expected_services "${prof}")"
  for svc in "${svcs[@]}"; do
    if [[ "${svc}" == "${needle}" ]]; then
      return 0
    fi
  done
  return 1
}

profile_default_compose_files() {
  local prof="$1"
  local use_secrets="${2:-auto}"
  local files="docker-compose.yml"

  case "${prof}" in
    b)        files="${files}:docker-compose.profile-b.yml" ;;
    c)        files="${files}:docker-compose.profile-c.yml" ;;
    baseline) files="${files}:docker-compose.observability.yml" ;;
  esac

  local include_secrets=false
  if [[ "${use_secrets}" == "true" ]]; then
    include_secrets=true
  elif [[ "${use_secrets}" == "auto" ]]; then
    if [[ ":${COMPOSE_FILE:-}:" == *":docker-compose.secrets.yml:"* ]]; then
      include_secrets=true
    elif [[ -n "${ZITADEL_MASTERKEY_HOST_FILE:-}" ]]; then
      local mk_path
      mk_path="$(resolve_project_path "${ZITADEL_MASTERKEY_HOST_FILE}")"
      [[ -f "${mk_path}" ]] && include_secrets=true
    fi
  fi

  if [[ "${include_secrets}" == "true" ]]; then
    files="${files}:docker-compose.secrets.yml"
  fi
  printf '%s\n' "${files}"
}

detect_running_profile() {
  # Inspects live running containers of project 'zitadel'.
  # Prints: stopped | a | b | c | baseline | custom
  if ! command -v docker >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
    printf 'unavailable\n'
    return 0
  fi

  local -a running_svcs=()
  mapfile -t running_svcs < <(
    docker ps \
      --filter "label=com.docker.compose.project=zitadel" \
      --format '{{.Label "com.docker.compose.service"}}' 2>/dev/null | sort -u
  )

  if (( ${#running_svcs[@]} == 0 )); then
    printf 'stopped\n'
    return 0
  fi

  local api_cid label_val norm_label
  api_cid="$(
    docker ps -q \
      --filter "label=com.docker.compose.project=zitadel" \
      --filter "label=com.docker.compose.service=zitadel-api" 2>/dev/null | head -n1
  )"

  local has_obs=false has_proxy=false has_mail=false has_login=false svc
  for svc in "${running_svcs[@]}"; do
    case "${svc}" in
      prometheus|alertmanager|postgres-exporter|blackbox-exporter) has_obs=true ;;
      proxy)         has_proxy=true ;;
      mail-relay)    has_mail=true ;;
      zitadel-login) has_login=true ;;
    esac
  done

  if [[ -n "${api_cid}" ]]; then
    label_val="$(docker inspect -f '{{index .Config.Labels "com.ewapp.resource.profile"}}' "${api_cid}" 2>/dev/null || true)"
    if [[ -n "${label_val}" ]] && norm_label="$(normalize_profile_name "${label_val}" 2>/dev/null)"; then
      # Cross-check topology so manual extra containers still flag accurately
      if [[ "${norm_label}" == "a" && "${has_obs}" == "true" ]]; then
        printf 'custom\n'
        return 0
      fi
      printf '%s\n' "${norm_label}"
      return 0
    fi
  fi

  # Fallback inference for pre-label legacy containers
  if [[ "${has_obs}" == "true" ]]; then
    printf 'baseline\n'
  elif [[ "${has_proxy}" == "true" || "${has_mail}" == "true" ]]; then
    if [[ -n "${api_cid}" ]]; then
      local mem_bytes
      mem_bytes="$(docker inspect -f '{{.HostConfig.Memory}}' "${api_cid}" 2>/dev/null || echo 0)"
      if [[ "${mem_bytes}" =~ ^[0-9]+$ ]] && (( mem_bytes >= 800000000 )); then
        printf 'baseline\n'
        return 0
      fi
    fi
    printf 'a\n'
  elif [[ "${has_login}" == "true" ]]; then
    printf 'b\n'
  else
    printf 'c\n'
  fi
}

dc() {
  local -a compose_args=(--project-directory "${PROJECT_DIR}" --env-file "${ENV_FILE}")
  local effective_files="${COMPOSE_FILE:-}"
  if [[ -z "${effective_files}" ]]; then
    effective_files="$(profile_default_compose_files "$(active_profile)" "auto")"
  fi

  local -a files=()
  local item
  IFS=':' read -r -a files <<< "${effective_files}"
  for item in "${files[@]}"; do
    [[ -z "${item}" ]] && continue
    if [[ "${item}" != /* ]]; then
      item="${PROJECT_DIR}/${item}"
    fi
    compose_args+=(-f "${item}")
  done

  local prof
  prof="$(active_profile)"
  if [[ "${prof}" == "baseline" && ":${effective_files}:" == *":docker-compose.observability.yml:"* && -z "${COMPOSE_PROFILES:-}" ]]; then
    compose_args+=(--profile observability)
  fi

  docker compose "${compose_args[@]}" "$@"
}

require_docker_access() {
  if ! docker info >/dev/null 2>&1; then
    die "Cannot access the Docker daemon. Ensure Docker is running and re-run with sudo if needed (e.g. sudo $0)."
  fi
}

acquire_lock() {
  if [[ "${EWAPP_LOCK_HELD:-0}" == "1" ]]; then
    return 0
  fi
  local lock_file="${PROJECT_DIR}/.ops.lock"
  if command -v flock >/dev/null 2>&1; then
    exec 9>"${lock_file}"
    if ! flock -n 9; then
      die "Another ewapp-identity operation is already running (lock: ${lock_file})."
    fi
    export EWAPP_LOCK_HELD=1
  fi
}

send_alert() {
  local severity="${1:-INFO}"
  local message="${2:-}"
  [[ -z "${ALERT_WEBHOOK_URL}" ]] && return 0
  command -v curl >/dev/null 2>&1 || return 0

  local host escaped payload
  host="$(hostname -f 2>/dev/null || hostname)"
  escaped="${message//\\/\\\\}"
  escaped="${escaped//\"/\\\"}"
  escaped="${escaped//$'\n'/\\n}"
  payload="{\"text\":\"[ewapp-identity][${host}][${severity}] ${escaped}\",\"content\":\"[ewapp-identity][${host}][${severity}] ${escaped}\"}"

  if ! curl -fsS -m 10 -H "Content-Type: application/json" -d "${payload}" "${ALERT_WEBHOOK_URL}" >/dev/null 2>&1; then
    log "WARN" "Failed to deliver alert webhook to configured ALERT_WEBHOOK_URL."
  fi
}

resolve_project_path() {
  local raw="$1"
  if [[ -z "${raw}" ]]; then
    return 0
  fi
  if [[ "${raw}" == /* ]]; then
    printf '%s\n' "${raw}"
  else
    printf '%s/%s\n' "${PROJECT_DIR}" "${raw#./}"
  fi
}

validate_pg_identifier() {
  local value="$1"
  local label="${2:-identifier}"
  if [[ -z "${value}" || ! "${value}" =~ ^[A-Za-z_][A-Za-z0-9_-]*$ ]]; then
    die "Invalid PostgreSQL ${label}: '${value}'."
  fi
}

sha256_file() {
  local target="$1"
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "${target}" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "${target}" | awk '{print $1}'
  else
    die "Neither 'sha256sum' nor 'shasum' is available to compute checksums."
  fi
}

meta_get() {
  local meta_file="$1"
  local key="$2"
  [[ -f "${meta_file}" ]] || return 0
  awk -F'=' -v k="${key}" '$1 == k {sub(/^[^=]*=/, ""); print; exit}' "${meta_file}"
}

rotate_ops_logs() {
  # Avoid dual-rotation race when system logrotate manages OPS_LOG_DIR (AUD-012)
  if [[ -f "/etc/logrotate.d/ewapp-identity" ]]; then
    return 0
  fi
  [[ -f "${OPS_LOG_FILE}" ]] || return 0
  local size
  size="$(wc -c < "${OPS_LOG_FILE}" 2>/dev/null || echo 0)"
  if (( size < OPS_LOG_MAX_BYTES )); then
    return 0
  fi

  local i
  for (( i = OPS_LOG_KEEP - 1; i >= 1; i-- )); do
    if [[ -f "${OPS_LOG_FILE}.${i}.gz" ]]; then
      mv -f "${OPS_LOG_FILE}.${i}.gz" "${OPS_LOG_FILE}.$((i + 1)).gz"
    fi
  done
  rm -f "${OPS_LOG_FILE}.$((OPS_LOG_KEEP + 1)).gz" 2>/dev/null || true

  cp "${OPS_LOG_FILE}" "${OPS_LOG_FILE}.1"
  : > "${OPS_LOG_FILE}"
  if command -v gzip >/dev/null 2>&1; then
    gzip -f "${OPS_LOG_FILE}.1"
  fi
}

wait_for_service_healthy() {
  local service="$1"
  local timeout="${2:-180}"
  local elapsed=0
  local cid status

  while (( elapsed < timeout )); do
    cid="$(dc ps -q "${service}" 2>/dev/null || true)"
    if [[ -n "${cid}" ]]; then
      status="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "${cid}" 2>/dev/null || echo "unknown")"
      if [[ "${status}" == "healthy" || "${status}" == "running" ]]; then
        log "INFO" "Service ${service} is ${status}."
        return 0
      fi
      if [[ "${status}" == "exited" || "${status}" == "dead" ]]; then
        log "ERROR" "Service ${service} entered state ${status}."
        return 1
      fi
    fi
    sleep 3
    elapsed=$((elapsed + 3))
  done

  log "ERROR" "Timed out after ${timeout}s waiting for ${service} to become healthy."
  return 1
}

set_env_var() {
  local key="$1"
  local value="$2"
  local tmp_file="${ENV_FILE}.tmp.$$"

  awk -v k="${key}" -v v="${value}" '
    BEGIN { updated = 0 }
    index($0, k "=") == 1 {
      print k "=" v
      updated = 1
      next
    }
    { print }
    END {
      if (!updated) {
        print k "=" v
      }
    }
  ' "${ENV_FILE}" > "${tmp_file}"

  chmod --reference="${ENV_FILE}" "${tmp_file}" 2>/dev/null || chmod 600 "${tmp_file}"
  mv -f "${tmp_file}" "${ENV_FILE}"
}
