#!/usr/bin/env bash
# End-to-end test helper for the internal mail-relay sidecar.
# Checks mail-relay /healthz status and/or sends a test email through the live
# SMTP listener using whichever MAIL_PROVIDER is currently active in .env.
#
# Usage:
#   ./scripts/test-mail.sh --status
#   ./scripts/test-mail.sh [--subject "Custom Subject"] <recipient@example.com>
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_common.sh
source "${SCRIPT_DIR}/_common.sh"

STATUS_ONLY=false
SUBJECT="eWapp Identity - Test de correo (mail-relay)"
RECIPIENT=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --status)
      STATUS_ONLY=true
      shift
      ;;
    --subject)
      SUBJECT="${2:?--subject requires a value}"
      shift 2
      ;;
    -h|--help)
      cat <<EOF
Usage: $0 [OPTIONS] [recipient@example.com]
  --status              Query mail-relay /healthz status (active provider & config warnings) and exit.
  --subject TEXT        Custom email subject for the test message.
  recipient@example.com Destination email address to send a live test through mail-relay.

Examples:
  $0 --status
  $0 ops@ewapp.com.ar
EOF
      exit 0
      ;;
    *)
      if [[ -z "${RECIPIENT}" ]]; then
        RECIPIENT="$1"
        shift
      else
        die "Unknown argument: $1"
      fi
      ;;
  esac
done

require_docker_access
wait_for_service_healthy mail-relay 30 || die "Service 'mail-relay' is not healthy. Start stack with: docker compose up -d mail-relay"

HTTP_PORT="${MAIL_RELAY_HTTP_PORT:-8025}"
HEALTH_JSON="$(dc exec -T mail-relay python3 -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:${HTTP_PORT}/healthz', timeout=5).read().decode())")"
log "INFO" "mail-relay /healthz: ${HEALTH_JSON}"

if [[ "${STATUS_ONLY}" == "true" ]]; then
  exit 0
fi

if [[ -z "${RECIPIENT}" ]]; then
  die "Missing recipient email address. Usage: $0 [--status] <recipient@example.com>"
fi

log "INFO" "Sending test email to '${RECIPIENT}' via mail-relay (MAIL_PROVIDER=${MAIL_PROVIDER:-brevo})..."
dc exec -T mail-relay python3 -m mail_relay.selftest --subject "${SUBJECT}" "${RECIPIENT}"
