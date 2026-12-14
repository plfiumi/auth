#!/usr/bin/env bash
# Preflight and configuration diagnostics for eWapp Identity Platform.
# Safe, read-only checks covering secrets, permissions, compose config, SMTP, and backups.
# Usage: ./scripts/doctor.sh [--skip-mail|--skip-smtp] [--skip-docker]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_common.sh
source "${SCRIPT_DIR}/_common.sh"

SKIP_SMTP=false
SKIP_DOCKER=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --skip-smtp|--skip-mail)
      SKIP_SMTP=true
      shift
      ;;
    --skip-docker)
      SKIP_DOCKER=true
      shift
      ;;
    -h|--help)
      echo "Usage: $0 [--skip-mail|--skip-smtp] [--skip-docker]"
      exit 0
      ;;
    *)
      die "Unknown argument: $1"
      ;;
  esac
done

PASS_COUNT=0
WARN_COUNT=0
FAIL_COUNT=0

pass() { printf '[PASS] %s\n' "$*"; PASS_COUNT=$((PASS_COUNT + 1)); }
warn() { printf '[WARN] %s\n' "$*"; WARN_COUNT=$((WARN_COUNT + 1)); }
fail() { printf '[FAIL] %s\n' "$*"; FAIL_COUNT=$((FAIL_COUNT + 1)); }

echo "=== eWapp Identity Doctor (${PROJECT_DIR}) ==="

# 1. .env file permissions
env_perm="$(stat -c '%a' "${ENV_FILE}" 2>/dev/null || echo "")"
if [[ "${env_perm}" == "600" || "${env_perm}" == "400" ]]; then
  pass ".env permissions are restrictive (${env_perm})"
elif [[ -n "${env_perm}" ]]; then
  warn ".env permissions are ${env_perm}; recommended: chmod 600 .env"
fi

# 2. Domain consistency
if [[ -z "${ZITADEL_DOMAIN:-}" || -z "${ZITADEL_BASE_URL:-}" ]]; then
  fail "ZITADEL_DOMAIN and ZITADEL_BASE_URL must both be set"
elif [[ "${ZITADEL_BASE_URL}" != *"${ZITADEL_DOMAIN}"* ]]; then
  fail "ZITADEL_BASE_URL (${ZITADEL_BASE_URL}) does not match ZITADEL_DOMAIN (${ZITADEL_DOMAIN})"
else
  pass "Domain configuration consistent (${ZITADEL_BASE_URL})"
fi

# 2b. Resource & memory optimization profile
ACTIVE_PROF=""
if ACTIVE_PROF="$(normalize_profile_name "${RESOURCE_PROFILE:-a}" 2>/dev/null)"; then
  pass "Resource profile configured: ${ACTIVE_PROF} — $(profile_title "${ACTIVE_PROF}") [ceiling: $(profile_ceiling_mb "${ACTIVE_PROF}") MB]"
else
  fail "Invalid RESOURCE_PROFILE='${RESOURCE_PROFILE:-}' in .env (valid: a, b, c, baseline)"
  ACTIVE_PROF="a"
fi

# 3. Masterkey validation (either env var or secret file, resolving relative paths against PROJECT_DIR)
MASTERKEY_VALUE=""
MASTERKEY_RESOLVED_FILE="$(resolve_project_path "${ZITADEL_MASTERKEY_HOST_FILE:-}")"
if [[ -n "${MASTERKEY_RESOLVED_FILE}" && -f "${MASTERKEY_RESOLVED_FILE}" ]]; then
  MASTERKEY_VALUE="$(tr -d '\r\n' < "${MASTERKEY_RESOLVED_FILE}")"
  mk_perm="$(stat -c '%a' "${MASTERKEY_RESOLVED_FILE}" 2>/dev/null || echo "")"
  mk_uid="$(stat -c '%u' "${MASTERKEY_RESOLVED_FILE}" 2>/dev/null || echo "")"
  if [[ "${mk_perm}" != "400" && "${mk_perm}" != "600" && "${mk_perm}" != "440" ]]; then
    warn "Masterkey file ${MASTERKEY_RESOLVED_FILE} permissions are ${mk_perm}; recommended: chmod 400 (owned by UID ${ZITADEL_UID:-1000})"
  fi
  if [[ -n "${mk_uid}" && "${mk_uid}" != "${ZITADEL_UID:-1000}" && "${mk_perm}" == "400" ]]; then
    fail "Masterkey file ${MASTERKEY_RESOLVED_FILE} is chmod 400 owned by UID ${mk_uid}, but zitadel-api runs as UID ${ZITADEL_UID:-1000} (run: chown ${ZITADEL_UID:-1000}:${ZITADEL_GID:-1000} '${MASTERKEY_RESOLVED_FILE}')"
  fi
else
  MASTERKEY_VALUE="${ZITADEL_MASTERKEY:-}"
fi

if [[ -z "${MASTERKEY_VALUE}" || "${MASTERKEY_VALUE}" == REPLACE_WITH_* ]]; then
  fail "ZITADEL_MASTERKEY is missing or still uses the example placeholder"
elif [[ "${#MASTERKEY_VALUE}" -ne 32 ]]; then
  fail "ZITADEL_MASTERKEY length is ${#MASTERKEY_VALUE} (must be EXACTLY 32 characters)"
else
  pass "ZITADEL_MASTERKEY is set with exact length 32"
fi

# 3b. First-instance bootstrap admin password change policy & PAT expiration hygiene (AUD-001 / AUD-003)
if [[ "${ZITADEL_FIRSTINSTANCE_PASSWORD_CHANGE_REQUIRED:-true}" != "true" ]]; then
  warn "ZITADEL_FIRSTINSTANCE_PASSWORD_CHANGE_REQUIRED is disabled; set true to enforce password rotation on fresh boot"
else
  pass "First-instance bootstrap admin password rotation enforced"
fi

if [[ -n "${LOGIN_CLIENT_PAT_EXPIRATION:-}" ]]; then
  pat_year="${LOGIN_CLIENT_PAT_EXPIRATION%%-*}"
  if [[ "${pat_year}" =~ ^[0-9]{4}$ ]] && (( pat_year >= 2040 )); then
    warn "LOGIN_CLIENT_PAT_EXPIRATION (${LOGIN_CLIENT_PAT_EXPIRATION}) exceeds recommended annual rotation horizon"
  else
    pat_epoch="$(date -u -d "${LOGIN_CLIENT_PAT_EXPIRATION}" +%s 2>/dev/null || echo 0)"
    now_epoch="$(date -u +%s)"
    if (( pat_epoch > 0 )); then
      pat_days=$(( (pat_epoch - now_epoch) / 86400 ))
      if (( pat_days < 0 )); then
        fail "LOGIN_CLIENT_PAT_EXPIRATION (${LOGIN_CLIENT_PAT_EXPIRATION}) is already expired!"
      elif (( pat_days < 30 )); then
        warn "LOGIN_CLIENT_PAT_EXPIRATION expires in ${pat_days} days (${LOGIN_CLIENT_PAT_EXPIRATION})"
      else
        pass "LOGIN_CLIENT_PAT_EXPIRATION valid (${pat_days} days remaining)"
      fi
    fi
  fi
fi

# 4. Database credentials
if [[ -z "${POSTGRES_ADMIN_PASSWORD:-}" || "${POSTGRES_ADMIN_PASSWORD}" == REPLACE_WITH_* ]]; then
  fail "POSTGRES_ADMIN_PASSWORD is missing or uses the example placeholder"
else
  pass "POSTGRES_ADMIN_PASSWORD is configured"
fi

if [[ -z "${ZITADEL_DB_USER:-}" || -z "${ZITADEL_DB_PASSWORD:-}" ]]; then
  warn "ZITADEL_DB_USER/ZITADEL_DB_PASSWORD not set; falling back to PostgreSQL superuser (${POSTGRES_ADMIN_USER:-postgres})"
elif [[ "${ZITADEL_DB_PASSWORD}" == REPLACE_WITH_* ]]; then
  fail "ZITADEL_DB_PASSWORD still uses the example placeholder"
else
  pass "Dedicated PostgreSQL runtime user configured (${ZITADEL_DB_USER})"
fi

if [[ -z "${POSTGRES_EXPORTER_USER:-}" || -z "${POSTGRES_EXPORTER_PASSWORD:-}" ]]; then
  warn "POSTGRES_EXPORTER_USER/PASSWORD not set; observability overlay will fall back to admin user (run setup-db-exporter-role.sh)"
elif [[ "${POSTGRES_EXPORTER_USER}" == pg_* ]]; then
  fail "POSTGRES_EXPORTER_USER ('${POSTGRES_EXPORTER_USER}') starts with 'pg_' which is reserved by PostgreSQL; rename to e.g. 'zitadel_exporter'"
elif [[ "${POSTGRES_EXPORTER_PASSWORD}" == REPLACE_WITH_* ]]; then
  warn "POSTGRES_EXPORTER_PASSWORD still uses the example placeholder (update before enabling observability overlay)"
else
  pass "Dedicated PostgreSQL exporter user configured (${POSTGRES_EXPORTER_USER})"
fi

# 5. Email / Mail Relay configuration & optional upstream reachability probe
MAIL_PROVIDER_VAL="${MAIL_PROVIDER:-brevo}"
MAIL_PROVIDER_VAL="${MAIL_PROVIDER_VAL,,}"
MAIL_SENDER_EFFECTIVE="${MAIL_SENDER_ADDRESS:-${SMTP_SENDER_ADDRESS:-}}"

is_mail_placeholder() {
  local v="${1:-}"
  [[ -z "${v}" || "${v}" == REPLACE_WITH_* || "${v}" == your_* || "${v}" == YOUR_* ]]
}

check_tcp_endpoint() {
  local host="$1"
  local port="$2"
  local label="$3"
  if [[ -n "${host}" && "${port}" =~ ^[0-9]+$ ]]; then
    if timeout 5 bash -c "exec 3<>/dev/tcp/${host}/${port}" 2>/dev/null; then
      pass "${label} TCP reachability verified (${host}:${port})"
    else
      warn "Could not open TCP connection to ${label} (${host}:${port})"
    fi
  fi
}

if [[ -f "${PROJECT_DIR}/mail-relay/mail_relay/server.py" ]]; then
  pass "Internal mail-relay package present (mail-relay/mail_relay/server.py)"
else
  fail "Missing ${PROJECT_DIR}/mail-relay/mail_relay/server.py"
fi

if [[ -n "${MAIL_RELAY_AUTH_USER:-}" && -z "${MAIL_RELAY_AUTH_PASSWORD:-}" ]] \
  || [[ -z "${MAIL_RELAY_AUTH_USER:-}" && -n "${MAIL_RELAY_AUTH_PASSWORD:-}" ]]; then
  fail "MAIL_RELAY_AUTH_USER and MAIL_RELAY_AUTH_PASSWORD must either both be set or both be empty"
fi

if [[ "${MAIL_PROVIDER_VAL}" != "log" ]] && is_mail_placeholder "${MAIL_SENDER_EFFECTIVE}"; then
  warn "MAIL_SENDER_ADDRESS is empty or uses a placeholder"
elif [[ -n "${MAIL_SENDER_EFFECTIVE}" ]]; then
  pass "Mail sender configured (${MAIL_SENDER_EFFECTIVE})"
fi

if ! profile_has_service "${ACTIVE_PROF}" "mail-relay"; then
  if [[ -n "${DIRECT_SMTP_HOST:-}" ]]; then
    pass "Profile '${ACTIVE_PROF}' omits mail-relay sidecar; DIRECT_SMTP_HOST configured (${DIRECT_SMTP_HOST})"
  else
    pass "Profile '${ACTIVE_PROF}' omits mail-relay sidecar (outbound email disabled at zero-moment unless DIRECT_SMTP_HOST is set)"
  fi
else
  case "${MAIL_PROVIDER_VAL}" in
  brevo)
    brevo_url="${BREVO_API_URL:-https://api.brevo.com/v3/smtp/email}"
    if [[ "${brevo_url}" != https://* ]]; then
      fail "BREVO_API_URL (${brevo_url}) must use https://"
    fi
    if is_mail_placeholder "${BREVO_API_KEY:-}"; then
      if [[ "${MAIL_STRICT_CONFIG:-false}" == "true" ]]; then
        fail "MAIL_PROVIDER=brevo with MAIL_STRICT_CONFIG=true, but BREVO_API_KEY is missing or placeholder"
      else
        warn "MAIL_PROVIDER=brevo selected, but BREVO_API_KEY is missing or placeholder"
      fi
    else
      pass "Mail provider configured: brevo (Brevo API v3 -> ${brevo_url})"
      if [[ "${SKIP_SMTP}" != "true" ]]; then
        brevo_host="${brevo_url#https://}"
        brevo_host="${brevo_host%%/*}"
        brevo_port="443"
        if [[ "${brevo_host}" == *:* ]]; then
          brevo_port="${brevo_host##*:}"
          brevo_host="${brevo_host%:*}"
        fi
        check_tcp_endpoint "${brevo_host}" "${brevo_port}" "Brevo API"
      fi
    fi
    ;;
  brevo-smtp)
    bsmtp_host="${BREVO_SMTP_HOST:-smtp-relay.brevo.com:587}"
    bsmtp_user="${BREVO_SMTP_USER:-${SMTP_USER:-}}"
    bsmtp_pass="${BREVO_SMTP_PASSWORD:-${SMTP_PASSWORD:-}}"
    if is_mail_placeholder "${bsmtp_user}" || is_mail_placeholder "${bsmtp_pass}"; then
      if [[ "${MAIL_STRICT_CONFIG:-false}" == "true" ]]; then
        fail "MAIL_PROVIDER=brevo-smtp with MAIL_STRICT_CONFIG=true, but BREVO_SMTP_USER/PASSWORD are missing or placeholder"
      else
        warn "MAIL_PROVIDER=brevo-smtp credentials appear unconfigured or placeholder (${bsmtp_host})"
      fi
    else
      pass "Mail provider configured: brevo-smtp (${bsmtp_host})"
      if [[ "${SKIP_SMTP}" != "true" ]]; then
        check_tcp_endpoint "${bsmtp_host%:*}" "${bsmtp_host##*:}" "Brevo SMTP"
      fi
    fi
    ;;
  smtp)
    if [[ -z "${SMTP_HOST:-}" ]]; then
      fail "MAIL_PROVIDER=smtp selected, but SMTP_HOST is empty"
    elif [[ "${SMTP_TLS:-true}" == "true" ]] && (is_mail_placeholder "${SMTP_USER:-}" || is_mail_placeholder "${SMTP_PASSWORD:-}"); then
      if [[ "${MAIL_STRICT_CONFIG:-false}" == "true" ]]; then
        fail "MAIL_PROVIDER=smtp with MAIL_STRICT_CONFIG=true, but SMTP_USER/PASSWORD are missing or placeholder"
      else
        warn "MAIL_PROVIDER=smtp credentials appear unconfigured or placeholder (${SMTP_HOST})"
      fi
    else
      pass "Mail provider configured: smtp (${SMTP_HOST}, tls=${SMTP_TLS:-true})"
      if [[ "${SKIP_SMTP}" != "true" ]]; then
        smtp_h="${SMTP_HOST%:*}"
        smtp_p="${SMTP_HOST##*:}"
        if [[ "${smtp_h}" == "${smtp_p}" ]]; then
          smtp_p="$([[ "${SMTP_TLS:-true}" == "true" ]] && echo 587 || echo 25)"
        fi
        check_tcp_endpoint "${smtp_h}" "${smtp_p}" "SMTP"
      fi
    fi
    ;;
  log)
    pass "Mail provider configured: log (local dev/debug sink; external delivery disabled)"
    if [[ "${MAIL_LOG_BODY:-false}" == "true" ]]; then
      warn "MAIL_LOG_BODY=true logs full email bodies (including OTP/reset links); keep false in production"
    fi
    ;;
  *)
    fail "Invalid MAIL_PROVIDER='${MAIL_PROVIDER_VAL}' (supported: brevo, brevo-smtp, smtp, log)"
    ;;
esac
fi

# 6. Traefik dynamic configuration
if [[ -f "${PROJECT_DIR}/traefik/dynamic.yml" ]]; then
  pass "Traefik dynamic config present (traefik/dynamic.yml; no Docker socket needed)"
else
  fail "Missing ${PROJECT_DIR}/traefik/dynamic.yml"
fi

# 7. Backup & encryption hygiene (AUD-004)
if [[ -n "${BACKUP_AGE_RECIPIENT}" ]]; then
  if command -v age >/dev/null 2>&1; then
    pass "Backup encryption enabled via age (${BACKUP_AGE_RECIPIENT:0:12}...)"
  else
    fail "BACKUP_AGE_RECIPIENT is set, but 'age' binary is not installed"
  fi
  if [[ "${BACKUP_ENCRYPTION_REQUIRED}" != "true" ]]; then
    warn "BACKUP_ENCRYPTION_REQUIRED is false; set true in production to fail closed if encryption key is cleared"
  fi
elif [[ -n "${BACKUP_RCLONE_REMOTE}" ]]; then
  fail "BACKUP_RCLONE_REMOTE is set without BACKUP_AGE_RECIPIENT (offsite backups must be encrypted)"
else
  warn "Backup encryption (BACKUP_AGE_RECIPIENT) is not configured"
fi

if [[ -d "${BACKUP_DIR}" && -w "${BACKUP_DIR}" ]]; then
  pass "Backup directory is writable (${BACKUP_DIR})"
else
  warn "Backup directory ${BACKUP_DIR} does not exist or is not writable by current user"
fi

# 8. Docker & Compose validation
if [[ "${SKIP_DOCKER}" != "true" ]]; then
  if command -v docker >/dev/null 2>&1; then
    if dc config -q >/dev/null 2>&1; then
      pass "docker compose config is valid"
    else
      fail "docker compose config failed validation"
    fi
    if docker info >/dev/null 2>&1; then
      pass "Docker daemon is reachable"
      RUN_PROF="$(detect_running_profile)"
      if [[ "${RUN_PROF}" == "stopped" ]]; then
        warn "Stack is currently stopped (0 containers running; configured profile: ${ACTIVE_PROF})"
      elif [[ "${RUN_PROF}" == "${ACTIVE_PROF}" ]]; then
        pass "Running Docker profile matches .env (${RUN_PROF})"
      else
        warn "Running Docker profile (${RUN_PROF}) differs from .env (${ACTIVE_PROF}); reconcile with: sudo ./scripts/profile.sh switch ${ACTIVE_PROF}"
      fi
    else
      warn "Docker daemon is not reachable by current user (may require sudo)"
    fi
  else
    fail "Docker CLI is not installed"
  fi
fi

# 9. Operational tooling availability
for tool in curl flock gzip python3 openssl; do
  if command -v "${tool}" >/dev/null 2>&1; then
    pass "Tool available: ${tool}"
  else
    warn "Optional tool missing: ${tool}"
  fi
done

echo "----------------------------------------------"
printf 'Summary: %d passed, %d warnings, %d failed\n' "${PASS_COUNT}" "${WARN_COUNT}" "${FAIL_COUNT}"

if (( FAIL_COUNT > 0 )); then
  exit 1
fi
