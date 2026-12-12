#!/usr/bin/env bash
# End-to-end synthetic smoke test for eWapp Identity Platform (ZITADEL v4).
# Validates internal Traefik routing, OIDC discovery, Login V2 health, metrics isolation,
# and (optionally) external HTTPS/Nginx + TLS certificate expiry.
# Usage: ./scripts/smoke-test.sh [--internal-only] [--external-only] [--cert-warn-days N]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_common.sh
source "${SCRIPT_DIR}/_common.sh"

RUN_INTERNAL=true
RUN_EXTERNAL=true
CERT_WARN_DAYS="${TLS_CERT_WARN_DAYS:-14}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --internal-only)
      RUN_EXTERNAL=false
      shift
      ;;
    --external-only)
      RUN_INTERNAL=false
      shift
      ;;
    --cert-warn-days)
      CERT_WARN_DAYS="${2:?--cert-warn-days requires an integer}"
      shift 2
      ;;
    -h|--help)
      cat <<EOF
Usage: $0 [OPTIONS]
  --internal-only       Test only via local Traefik (${PROXY_HTTP_BIND_IP:-127.0.0.1}:${PROXY_HTTP_PUBLISHED_PORT:-8080}).
  --external-only       Test only via public URL (${ZITADEL_BASE_URL}).
  --cert-warn-days N    Warn if TLS certificate expires in fewer than N days (default: 14).
EOF
      exit 0
      ;;
    *)
      die "Unknown argument: $1"
      ;;
  esac
done

command -v curl >/dev/null 2>&1 || die "'curl' is required for smoke-test.sh."

FAILURES=0
pass() { log "INFO" "[PASS] $*"; }
warn() { log "WARN" "[WARN] $*"; }
fail() { log "ERROR" "[FAIL] $*"; FAILURES=$((FAILURES + 1)); }

BIND_HOST="${PROXY_HTTP_BIND_IP:-${PROXY_BIND_IP:-127.0.0.1}}"
[[ "${BIND_HOST}" == "0.0.0.0" ]] && BIND_HOST="127.0.0.1"
PROXY_URL="http://${BIND_HOST}:${PROXY_HTTP_PUBLISHED_PORT:-8080}"
TIMEOUT="${SMOKE_TEST_TIMEOUT:-15}"

check_http_internal() {
  local path="$1"
  local expected_regex="$2"
  local label="$3"
  local code
  code="$(curl -sS -o /dev/null -w '%{http_code}' -m "${TIMEOUT}" \
    -H "Host: ${ZITADEL_DOMAIN}" \
    -H "X-Forwarded-Proto: ${ZITADEL_PUBLIC_SCHEME:-https}" \
    -H "X-Forwarded-Host: ${ZITADEL_DOMAIN}" \
    "${PROXY_URL}${path}" 2>/dev/null || echo "000")"
  if [[ "${code}" =~ ${expected_regex} ]]; then
    pass "Internal ${label} (${path}) -> HTTP ${code}"
  else
    fail "Internal ${label} (${path}) -> HTTP ${code} (expected /${expected_regex}/)"
  fi
}

if [[ "${RUN_INTERNAL}" == "true" ]]; then
  log "INFO" "Running internal smoke tests against ${PROXY_URL} (Host: ${ZITADEL_DOMAIN})..."
  check_http_internal "/debug/ready" "^200$" "ZITADEL readiness"
  check_http_internal "/ui/v2/login/healthy" "^200$" "Login V2 health"
  check_http_internal "/ui/v2/login" "^(200|30[1278])$" "Login V2 UI"
  check_http_internal "/debug/metrics" "^404$" "Metrics blocked on web entrypoint"

  oidc_body="$(curl -fsS -m "${TIMEOUT}" \
    -H "Host: ${ZITADEL_DOMAIN}" \
    -H "X-Forwarded-Proto: ${ZITADEL_PUBLIC_SCHEME:-https}" \
    -H "X-Forwarded-Host: ${ZITADEL_DOMAIN}" \
    "${PROXY_URL}/.well-known/openid-configuration" 2>/dev/null || true)"
  if [[ -n "${oidc_body}" && "${oidc_body}" == *"\"issuer\":\"${ZITADEL_BASE_URL}\""* ]]; then
    pass "Internal OIDC discovery issuer matches ${ZITADEL_BASE_URL}"
  elif [[ -n "${oidc_body}" && "${oidc_body}" == *"\"issuer\""* ]]; then
    warn "Internal OIDC discovery responded, but issuer did not exactly match ${ZITADEL_BASE_URL}"
  else
    fail "Internal OIDC discovery (/.well-known/openid-configuration) failed or returned invalid JSON"
  fi
fi

if [[ "${RUN_EXTERNAL}" == "true" ]]; then
  log "INFO" "Running external smoke tests against ${ZITADEL_BASE_URL}..."

  ext_oidc="$(curl -fsS -m "${TIMEOUT}" "${ZITADEL_BASE_URL}/.well-known/openid-configuration" 2>/dev/null || true)"
  if [[ -n "${ext_oidc}" && "${ext_oidc}" == *"\"issuer\":\"${ZITADEL_BASE_URL}\""* ]]; then
    pass "External OIDC discovery (${ZITADEL_BASE_URL}/.well-known/openid-configuration)"
  else
    fail "External OIDC discovery failed at ${ZITADEL_BASE_URL}/.well-known/openid-configuration"
  fi

  ext_login_code="$(curl -sS -o /dev/null -w '%{http_code}' -m "${TIMEOUT}" "${ZITADEL_BASE_URL}/ui/v2/login/healthy" 2>/dev/null || echo "000")"
  if [[ "${ext_login_code}" == "200" ]]; then
    pass "External Login V2 health -> HTTP 200"
  else
    fail "External Login V2 health -> HTTP ${ext_login_code}"
  fi

  ext_metrics_code="$(curl -sS -o /dev/null -w '%{http_code}' -m "${TIMEOUT}" "${ZITADEL_BASE_URL}/debug/metrics" 2>/dev/null || echo "000")"
  if [[ "${ext_metrics_code}" =~ ^(403|404)$ ]]; then
    pass "External /debug/metrics is blocked (HTTP ${ext_metrics_code})"
  else
    fail "External /debug/metrics returned unexpected HTTP ${ext_metrics_code} (should be 403 or 404)"
  fi

  # Check TLS certificate expiration when HTTPS and openssl are available
  if [[ "${ZITADEL_PUBLIC_SCHEME:-https}" == "https" ]] && command -v openssl >/dev/null 2>&1; then
    end_date="$(echo | openssl s_client -servername "${ZITADEL_DOMAIN}" -connect "${ZITADEL_DOMAIN}:${ZITADEL_EXTERNALPORT:-443}" 2>/dev/null \
      | openssl x509 -noout -enddate 2>/dev/null | cut -d= -f2 || true)"
    if [[ -n "${end_date}" ]]; then
      end_epoch="$(date -u -d "${end_date}" +%s 2>/dev/null || echo 0)"
      now_epoch="$(date -u +%s)"
      if (( end_epoch > 0 )); then
        days_left=$(( (end_epoch - now_epoch) / 86400 ))
        if (( days_left < 0 )); then
          fail "TLS certificate for ${ZITADEL_DOMAIN} EXPIRED ${days_left#-} days ago (${end_date})"
        elif (( days_left < CERT_WARN_DAYS )); then
          warn "TLS certificate for ${ZITADEL_DOMAIN} expires in ${days_left} days (${end_date})"
          send_alert "WARN" "TLS certificate for ${ZITADEL_DOMAIN} expires in ${days_left} days (${end_date})."
        else
          pass "TLS certificate for ${ZITADEL_DOMAIN} valid (${days_left} days remaining)"
        fi
      fi
    else
      warn "Could not inspect TLS certificate for ${ZITADEL_DOMAIN}:${ZITADEL_EXTERNALPORT:-443}"
    fi
  fi
fi

if (( FAILURES > 0 )); then
  die "Smoke test finished with ${FAILURES} failure(s)."
fi

log "INFO" "All smoke tests passed."
