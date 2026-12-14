#!/usr/bin/env bash
# Inspect and switch memory/resource optimization profiles in production.
#
# Profiles:
#   a        (DEFAULT) : Tuned Core, 5 containers, 764 MB ceiling (~360–470 MB RSS)
#   b                  : Lean Stack, 3 containers, 652 MB ceiling (~280–370 MB RSS)
#   c                  : Zero-Moment Ultra-Minimal, 2 containers, 400 MB ceiling (~185–250 MB RSS)
#   baseline           : Full Enterprise + Observability, 9 containers, 3,776 MB ceiling (~1.05–1.65 GB RSS)
#
# Usage:
#   ./scripts/profile.sh [status] [--short|--json]
#   ./scripts/profile.sh list
#   sudo ./scripts/profile.sh switch <a|b|c|baseline> [--dry-run] [--no-apply] [--yes] [--token-file <pat>]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_common.sh
source "${SCRIPT_DIR}/_common.sh"

usage() {
  cat <<EOF
Usage:
  $0 [status] [--short|--json]
      Show which resource profile is configured in .env and currently running in Docker,
      along with live container memory consumption (RSS) vs hard ceiling.

  $0 list
      List all 4 supported profiles (a, b, c, baseline), container counts, memory caps, and trade-offs.

  $0 switch <a|b|c|baseline> [OPTIONS]
      Switch the active resource profile in .env and reconcile running containers.

Switch Options:
  --dry-run             Preview .env changes, Nginx requirements, and Compose actions without modifying anything.
  --no-apply            Update .env variables only; do not restart or remove running containers yet.
  -y, --yes             Skip interactive confirmation prompt.
  --token-file PATH     Optional IAM_OWNER PAT file (or ZITADEL_PAT env var) to automatically toggle
                        ZITADEL's instance-level Login V2 flag (/v2/features/instance) when entering/leaving Profile C.
  --skip-smoke          Skip post-switch internal smoke-test.sh execution.
EOF
}

profile_capabilities_summary() {
  case "$1" in
    a)
      printf 'Login=Next.js Login V2 | Proxy=Traefik -> Host Nginx | Mail=mail-relay (%s) | Metrics=Off\n' "${MAIL_PROVIDER:-brevo}"
      ;;
    b)
      local mail_mode="Off (set DIRECT_SMTP_HOST for direct SMTP)"
      [[ -n "${DIRECT_SMTP_HOST:-}" ]] && mail_mode="Direct SMTP (${DIRECT_SMTP_HOST})"
      printf 'Login=Next.js Login V2 | Proxy=Direct Host Nginx (grpc_pass) | Mail=%s | Metrics=Off\n' "${mail_mode}"
      ;;
    c)
      local mail_mode_c="Off (Zero-Moment)"
      [[ -n "${DIRECT_SMTP_HOST:-}" ]] && mail_mode_c="Direct SMTP (${DIRECT_SMTP_HOST})"
      printf 'Login=Built-in Login V1 (/ui/login) | Proxy=Direct Host Nginx (100%% grpc_pass) | Mail=%s | Metrics=Off\n' "${mail_mode_c}"
      ;;
    baseline)
      printf 'Login=Next.js Login V2 | Proxy=Traefik -> Host Nginx | Mail=mail-relay (%s) | Metrics=Prometheus+Alertmanager\n' "${MAIL_PROVIDER:-brevo}"
      ;;
  esac
}

profile_nginx_template() {
  case "$1" in
    a|baseline) printf 'nginx/auth.ewapp.com.ar.conf.example\n' ;;
    b)          printf 'nginx/auth.ewapp.com.ar.profile-b.conf.example\n' ;;
    c)          printf 'nginx/auth.ewapp.com.ar.profile-c.conf.example\n' ;;
  esac
}

mem_to_mib() {
  # Converts strings like "198.5MiB", "1.12GiB", "940KiB", "0B" to floating MiB
  local raw="$1"
  awk -v s="${raw}" 'BEGIN {
    val = s + 0
    if (index(s, "GiB") > 0 || index(s, "GB") > 0)      printf "%.1f", val * 1024
    else if (index(s, "MiB") > 0 || index(s, "MB") > 0) printf "%.1f", val
    else if (index(s, "KiB") > 0 || index(s, "kB") > 0) printf "%.1f", val / 1024
    else if (index(s, "B") > 0)                         printf "%.1f", val / 1048576
    else                                                printf "0.0"
  }'
}

cmd_list() {
  cat <<'EOF'
=== eWapp Identity — Available Resource & Memory Profiles ===

PROFILE    CONTAINERS  HARD LIMIT  EST. REAL RSS      SAVINGS   SUMMARY & KEY TRADE-OFFS
-------    ----------  ----------  -------------      -------   ------------------------
a *        5 active    764 MB      ~360–470 MB        -80% cap  [DEFAULT] Tuned Core. Keeps Login V2, Traefik & Brevo HTTPS mail-relay. Drops Prometheus/Alertmanager.
b          3 active    652 MB      ~280–370 MB        -83% cap  Lean Stack. Keeps Login V2; removes Traefik & mail-relay (requires direct Host Nginx grpc_pass).
c          2 active    400 MB      ~185–250 MB        -89% cap  Zero-Moment Ultra-Minimal. Only postgres + zitadel-api (built-in Login V1 UI, no sidecars/mail).
baseline   9 active    3,776 MB    ~1,050–1,650 MB    Baseline  Full Enterprise headroom (1g PG/API, 100 PG conns, 10s probes) + Prometheus/Alertmanager/Exporters.

(*) Default profile out of the box. Docs & infographics: docs/technical/05-perfiles-memoria-y-optimizacion-recursos.md
EOF
}

cmd_status() {
  local mode="full"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --short) mode="short"; shift ;;
      --json)  mode="json"; shift ;;
      -h|--help) usage; exit 0 ;;
      *) die "Unknown status option: $1" ;;
    esac
  done

  local cfg_prof run_prof sync_state expected_count running_count
  local -a expected_arr=()
  cfg_prof="$(active_profile)"
  run_prof="$(detect_running_profile)"
  read -r -a expected_arr <<< "$(profile_expected_services "${cfg_prof}")"
  expected_count="${#expected_arr[@]}"

  if [[ "${run_prof}" == "unavailable" ]]; then
    sync_state="DOCKER_UNAVAILABLE"
  elif [[ "${run_prof}" == "stopped" ]]; then
    sync_state="STOPPED"
  elif [[ "${run_prof}" == "${cfg_prof}" ]]; then
    sync_state="IN_SYNC"
  else
    sync_state="DRIFT"
  fi

  local total_rss_mib="0.0"
  running_count=0
  local -a table_rows=()

  if [[ "${run_prof}" != "unavailable" && "${run_prof}" != "stopped" ]]; then
    local -a cids=()
    mapfile -t cids < <(
      docker ps -q --filter "label=com.docker.compose.project=zitadel" 2>/dev/null
    )
    running_count="${#cids[@]}"

    # Collect one-shot memory stats mapped by container ID (short 12-char)
    declare -A mem_usage_map=()
    declare -A mem_raw_map=()
    if (( running_count > 0 )); then
      local scid susage sfirst
      while IFS='|' read -r scid susage; do
        [[ -z "${scid}" ]] && continue
        sfirst="${susage%% / *}"
        mem_usage_map["${scid:0:12}"]="${susage}"
        mem_raw_map["${scid:0:12}"]="$(mem_to_mib "${sfirst}")"
      done < <(docker stats --no-stream --format '{{.ID}}|{{.MemUsage}}' "${cids[@]}" 2>/dev/null || true)
    fi

    local cid short_id svc state health prof_lbl mem_disp mib
    for cid in "${cids[@]}"; do
      short_id="${cid:0:12}"
      svc="$(docker inspect -f '{{index .Config.Labels "com.docker.compose.service"}}' "${cid}" 2>/dev/null || echo "unknown")"
      state="$(docker inspect -f '{{.State.Status}}' "${cid}" 2>/dev/null || echo "unknown")"
      health="$(docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}n/a{{end}}' "${cid}" 2>/dev/null || echo "n/a")"
      prof_lbl="$(docker inspect -f '{{index .Config.Labels "com.ewapp.resource.profile"}}' "${cid}" 2>/dev/null || true)"
      [[ -z "${prof_lbl}" ]] && prof_lbl="(legacy)"
      mem_disp="${mem_usage_map[${short_id}]:-n/a}"
      mib="${mem_raw_map[${short_id}]:-0.0}"
      total_rss_mib="$(awk -v a="${total_rss_mib}" -v b="${mib}" 'BEGIN { printf "%.1f", a + b }')"
      table_rows+=("$(printf '%-20s %-10s %-10s %-26s %s' "${svc}" "${state}" "${health}" "${mem_disp}" "${prof_lbl}")")
    done
  fi

  local active_ref="${run_prof}"
  if [[ "${active_ref}" == "stopped" || "${active_ref}" == "unavailable" || "${active_ref}" == "custom" ]]; then
    active_ref="${cfg_prof}"
  fi
  local ceiling_mb baseline_mb saved_pct eff_files
  ceiling_mb="$(profile_ceiling_mb "${active_ref}")"
  baseline_mb="3776"
  saved_pct="$(awk -v c="${ceiling_mb}" -v b="${baseline_mb}" 'BEGIN { if (b > 0 && c > 0) printf "%d", ((b - c) * 100 + (b / 2)) / b; else print 0 }')"
  eff_files="${COMPOSE_FILE:-$(profile_default_compose_files "${cfg_prof}" "auto")}"

  if [[ "${mode}" == "short" ]]; then
    printf 'RUNNING=%s | CONFIGURED=%s | SYNC=%s | CONTAINERS=%d/%d | RSS=%sMiB | LIMIT=%sMB (-%s%%)\n' \
      "${run_prof}" "${cfg_prof}" "${sync_state}" "${running_count}" "${expected_count}" "${total_rss_mib}" "${ceiling_mb}" "${saved_pct}"
    return 0
  fi

  if [[ "${mode}" == "json" ]]; then
    printf '{"configured_profile":"%s","running_profile":"%s","sync_state":"%s","running_containers":%d,"expected_containers":%d,"rss_mib":%s,"ceiling_mb":%s,"saved_ceiling_percent":%s,"compose_file":"%s"}\n' \
      "${cfg_prof}" "${run_prof}" "${sync_state}" "${running_count}" "${expected_count}" "${total_rss_mib}" "${ceiling_mb}" "${saved_pct}" "${eff_files}"
    return 0
  fi

  echo "=== eWapp Identity — Active Resource Profile ==="
  printf '  Configured (.env) : [%s] %s\n' "${cfg_prof^^}" "$(profile_title "${cfg_prof}")"
  if [[ "${run_prof}" == "stopped" || "${run_prof}" == "unavailable" || "${run_prof}" == "custom" ]]; then
    printf '  Running (Docker)  : %s\n' "${run_prof^^}"
  else
    printf '  Running (Docker)  : [%s] %s\n' "${run_prof^^}" "$(profile_title "${run_prof}")"
  fi
  printf '  Sync State        : %s\n' "${sync_state}"
  printf '  Compose Stack     : %s\n' "${eff_files}"
  if [[ -n "${COMPOSE_PROFILES:-}" ]]; then
    printf '  Compose Profiles  : %s\n' "${COMPOSE_PROFILES}"
  fi
  printf '  Containers        : %d running / %d expected in configured profile\n' "${running_count}" "${expected_count}"
  printf '  Memory Ceiling    : %s MB hard limit (-%s%% vs %s MB baseline | target RSS: %s)\n' \
    "${ceiling_mb}" "${saved_pct}" "${baseline_mb}" "$(profile_rss_range "${active_ref}")"
  if (( running_count > 0 )); then
    printf '  Live Memory Usage : %s MiB across %d running container(s)\n' "${total_rss_mib}" "${running_count}"
  fi
  printf '  Capabilities      : %s\n' "$(profile_capabilities_summary "${active_ref}")"
  printf '  Host Nginx Config : %s\n' "$(profile_nginx_template "${active_ref}")"

  if (( ${#table_rows[@]} > 0 )); then
    echo ""
    printf '  %-20s %-10s %-10s %-26s %s\n' "SERVICE" "STATE" "HEALTH" "MEM USAGE / LIMIT" "PROFILE LABEL"
    printf '  %-20s %-10s %-10s %-26s %s\n' "-------" "-----" "------" "-----------------" "-------------"
    local row
    while IFS= read -r row; do
      printf '  %s\n' "${row}"
    done < <(printf '%s\n' "${table_rows[@]}" | sort)
  fi

  if [[ "${sync_state}" == "DRIFT" ]]; then
    echo ""
    printf '  [NOTICE] Running containers (%s) differ from .env (%s). Reconcile with:\n' "${run_prof}" "${cfg_prof}"
    printf '           sudo ./scripts/profile.sh switch %s --yes\n' "${cfg_prof}"
  fi
}

build_profile_env_pairs() {
  local target="$1"
  local new_compose_files
  new_compose_files="$(profile_default_compose_files "${target}" "auto")"

  case "${target}" in
    a)
      cat <<EOF
RESOURCE_PROFILE=a
COMPOSE_FILE=${new_compose_files}
COMPOSE_PROFILES=
POSTGRES_MEM_LIMIT=192m
POSTGRES_CPUS=1.0
POSTGRES_SHM_SIZE=64m
POSTGRES_SHARED_BUFFERS=32MB
POSTGRES_EFFECTIVE_CACHE_SIZE=96MB
POSTGRES_WORK_MEM=2MB
POSTGRES_MAINTENANCE_WORK_MEM=16MB
POSTGRES_MAX_CONNECTIONS=25
ZITADEL_API_MEM_LIMIT=300m
ZITADEL_API_CPUS=1.0
ZITADEL_GOMEMLIMIT=220MiB
ZITADEL_GOGC=50
ZITADEL_GOMAXPROCS=1
ZITADEL_DB_MAX_OPEN_CONNS=8
ZITADEL_DB_MAX_IDLE_CONNS=2
ZITADEL_LOGIN_MEM_LIMIT=160m
ZITADEL_LOGIN_CPUS=0.5
ZITADEL_LOGIN_NODE_OPTIONS=--max-old-space-size=96
PROXY_MEM_LIMIT=64m
PROXY_CPUS=0.25
PROXY_GOMEMLIMIT=44MiB
PROXY_GOGC=50
MAIL_RELAY_MEM_LIMIT=48m
MAIL_RELAY_CPUS=0.25
TRAEFIK_ACCESSLOG_ENABLED=false
TRAEFIK_FILE_WATCH=false
ZITADEL_ACCESS_LOG_STDOUT_ENABLED=false
ZITADEL_INSTRUMENTATION_METRIC_EXPORTER_TYPE=none
APP_HEALTHCHECK_INTERVAL=60s
EOF
      ;;
    b)
      cat <<EOF
RESOURCE_PROFILE=b
COMPOSE_FILE=${new_compose_files}
COMPOSE_PROFILES=
POSTGRES_MEM_LIMIT=192m
POSTGRES_CPUS=1.0
POSTGRES_SHM_SIZE=64m
POSTGRES_SHARED_BUFFERS=32MB
POSTGRES_EFFECTIVE_CACHE_SIZE=96MB
POSTGRES_WORK_MEM=2MB
POSTGRES_MAINTENANCE_WORK_MEM=16MB
POSTGRES_MAX_CONNECTIONS=25
ZITADEL_API_MEM_LIMIT=300m
ZITADEL_API_CPUS=1.0
ZITADEL_GOMEMLIMIT=220MiB
ZITADEL_GOGC=50
ZITADEL_GOMAXPROCS=1
ZITADEL_DB_MAX_OPEN_CONNS=8
ZITADEL_DB_MAX_IDLE_CONNS=2
ZITADEL_LOGIN_MEM_LIMIT=160m
ZITADEL_LOGIN_CPUS=0.5
ZITADEL_LOGIN_NODE_OPTIONS=--max-old-space-size=96
ZITADEL_ACCESS_LOG_STDOUT_ENABLED=false
ZITADEL_INSTRUMENTATION_METRIC_EXPORTER_TYPE=none
APP_HEALTHCHECK_INTERVAL=60s
EOF
      ;;
    c)
      cat <<EOF
RESOURCE_PROFILE=c
COMPOSE_FILE=${new_compose_files}
COMPOSE_PROFILES=
POSTGRES_MEM_LIMIT=144m
POSTGRES_CPUS=0.75
POSTGRES_SHM_SIZE=64m
POSTGRES_SHARED_BUFFERS=24MB
POSTGRES_EFFECTIVE_CACHE_SIZE=72MB
POSTGRES_WORK_MEM=2MB
POSTGRES_MAINTENANCE_WORK_MEM=16MB
POSTGRES_MAX_CONNECTIONS=15
ZITADEL_API_MEM_LIMIT=256m
ZITADEL_API_CPUS=0.75
ZITADEL_GOMEMLIMIT=190MiB
ZITADEL_GOGC=40
ZITADEL_GOMAXPROCS=1
ZITADEL_DB_MAX_OPEN_CONNS=5
ZITADEL_DB_MAX_IDLE_CONNS=1
ZITADEL_ACCESS_LOG_STDOUT_ENABLED=false
ZITADEL_INSTRUMENTATION_METRIC_EXPORTER_TYPE=none
APP_HEALTHCHECK_INTERVAL=60s
EOF
      ;;
    baseline)
      cat <<EOF
RESOURCE_PROFILE=baseline
COMPOSE_FILE=${new_compose_files}
COMPOSE_PROFILES=observability
POSTGRES_MEM_LIMIT=1g
POSTGRES_CPUS=1.5
POSTGRES_SHM_SIZE=256m
POSTGRES_SHARED_BUFFERS=256MB
POSTGRES_EFFECTIVE_CACHE_SIZE=768MB
POSTGRES_WORK_MEM=8MB
POSTGRES_MAINTENANCE_WORK_MEM=64MB
POSTGRES_MAX_CONNECTIONS=100
ZITADEL_API_MEM_LIMIT=1g
ZITADEL_API_CPUS=1.5
ZITADEL_GOMEMLIMIT=850MiB
ZITADEL_GOGC=100
ZITADEL_GOMAXPROCS=2
ZITADEL_DB_MAX_OPEN_CONNS=25
ZITADEL_DB_MAX_IDLE_CONNS=10
ZITADEL_LOGIN_MEM_LIMIT=512m
ZITADEL_LOGIN_CPUS=1.0
ZITADEL_LOGIN_NODE_OPTIONS=--max-old-space-size=384
PROXY_MEM_LIMIT=256m
PROXY_CPUS=0.5
PROXY_GOMEMLIMIT=200MiB
PROXY_GOGC=100
MAIL_RELAY_MEM_LIMIT=128m
MAIL_RELAY_CPUS=0.25
TRAEFIK_ACCESSLOG_ENABLED=true
TRAEFIK_FILE_WATCH=true
ZITADEL_ACCESS_LOG_STDOUT_ENABLED=true
ZITADEL_INSTRUMENTATION_METRIC_EXPORTER_TYPE=prometheus
APP_HEALTHCHECK_INTERVAL=15s
EOF
      ;;
  esac
}

toggle_zitadel_login_v2_feature() {
  local target_prof="$1"
  local pat="$2"
  [[ -z "${pat}" ]] && return 0

  local bind_host api_base payload code
  bind_host="${PROXY_HTTP_BIND_IP:-${PROXY_BIND_IP:-127.0.0.1}}"
  [[ "${bind_host}" == "0.0.0.0" ]] && bind_host="127.0.0.1"
  api_base="http://${bind_host}:${PROXY_HTTP_PUBLISHED_PORT:-8080}"

  if [[ "${target_prof}" == "c" ]]; then
    payload='{"loginV2":{"required":false}}'
  else
    payload="{\"loginV2\":{\"required\":true,\"baseUri\":\"${ZITADEL_BASE_URL}/ui/v2/login/\"}}"
  fi

  log "INFO" "Updating ZITADEL instance feature loginV2 (/v2/features/instance) for profile '${target_prof}'..."
  code="$(
    curl -sS -o /dev/null -w '%{http_code}' -m 15 \
      -X PUT \
      -H "Host: ${ZITADEL_DOMAIN}" \
      -H "X-Forwarded-Proto: ${ZITADEL_PUBLIC_SCHEME:-https}" \
      -H "X-Forwarded-Host: ${ZITADEL_DOMAIN}" \
      -H "Authorization: Bearer ${pat}" \
      -H "Content-Type: application/json" \
      -d "${payload}" \
      "${api_base}/v2/features/instance" 2>/dev/null || echo "000"
  )"

  if [[ "${code}" =~ ^20[0-9]$ ]]; then
    log "INFO" "ZITADEL instance feature loginV2 updated (HTTP ${code})."
  else
    log "WARN" "Could not update /v2/features/instance automatically (HTTP ${code}). Verify Login V2 setting in ${ZITADEL_BASE_URL}/ui/console/instance?id=features."
  fi
}

cmd_switch() {
  local raw_target="${1:-}"
  [[ -n "${raw_target}" ]] || die "Usage: $0 switch <a|b|c|baseline> [--dry-run] [--no-apply] [--yes] [--token-file <pat>]"
  shift

  local target
  target="$(normalize_profile_name "${raw_target}")" \
    || die "Unknown profile '${raw_target}'. Valid profiles: a, b, c, baseline."

  local dry_run=false no_apply=false auto_yes=false skip_smoke=false token_file=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --dry-run)     dry_run=true; shift ;;
      --no-apply)    no_apply=true; shift ;;
      -y|--yes)      auto_yes=true; shift ;;
      --skip-smoke)  skip_smoke=true; shift ;;
      --token-file)
        token_file="${2:?--token-file requires a path}"
        shift 2
        ;;
      -h|--help) usage; exit 0 ;;
      *) die "Unknown switch option: $1" ;;
    esac
  done

  local pat="${ZITADEL_PAT:-}"
  if [[ -n "${token_file}" ]]; then
    local resolved_tf
    resolved_tf="$(resolve_project_path "${token_file}")"
    [[ -f "${resolved_tf}" ]] || die "Token file not found: ${resolved_tf}"
    pat="$(tr -d '\r\n' < "${resolved_tf}")"
  fi

  local prev_cfg prev_run nginx_tpl
  prev_cfg="$(active_profile)"
  prev_run="$(detect_running_profile)"
  nginx_tpl="$(profile_nginx_template "${target}")"

  local pairs
  pairs="$(build_profile_env_pairs "${target}")"

  if [[ "${dry_run}" == "true" ]]; then
    echo "=== [DRY-RUN] Profile Switch: ${prev_cfg} (running: ${prev_run}) -> ${target} ==="
    printf '  Target Title      : %s\n' "$(profile_title "${target}")"
    printf '  Memory Ceiling    : %s MB (target RSS: %s)\n' "$(profile_ceiling_mb "${target}")" "$(profile_rss_range "${target}")"
    printf '  Active Services   : %s\n' "$(profile_expected_services "${target}")"
    printf '  Host Nginx Config : %s\n\n' "${nginx_tpl}"
    echo "  Planned .env updates:"
    while IFS= read -r kv; do
      [[ -z "${kv}" ]] && continue
      printf '    %s\n' "${kv}"
    done <<< "${pairs}"
    echo ""
    if [[ "${no_apply}" == "true" ]]; then
      echo "  Action: update .env only (--no-apply)."
    else
      echo "  Action: update .env, run 'docker compose up -d --remove-orphans --wait', verify health & internal smoke test."
    fi
    return 0
  fi

  # Warn clearly if Host Nginx topology changes (Traefik <-> Direct Nginx grpc_pass)
  local prev_ref="${prev_run}"
  [[ "${prev_ref}" == "stopped" || "${prev_ref}" == "unavailable" || "${prev_ref}" == "custom" ]] && prev_ref="${prev_cfg}"
  local prev_nginx
  prev_nginx="$(profile_nginx_template "${prev_ref}")"

  if [[ "${prev_nginx}" != "${nginx_tpl}" ]]; then
    log "WARN" "Host Nginx routing mode changes between '${prev_ref}' and '${target}'!"
    log "WARN" "Ensure Host Nginx uses template '${nginx_tpl}' (adjusting port ${PROXY_HTTP_PUBLISHED_PORT:-8080} if customized) and reload nginx."
  fi

  if [[ ( "${target}" == "c" || "${prev_ref}" == "c" ) && "${target}" != "${prev_ref}" && -z "${pat}" ]]; then
    log "WARN" "Switching to/from Profile C (Login V1 <-> Login V2) on an already-initialized database also requires toggling 'Login V2' in ${ZITADEL_BASE_URL}/ui/console/instance?id=features (or pass --token-file <iam-owner.pat> / ZITADEL_PAT)."
  fi

  if [[ "${auto_yes}" != "true" && "${no_apply}" != "true" ]]; then
    local reply=""
    read -r -p "Switch eWapp Identity profile from '${prev_ref}' to '${target}' ($(profile_ceiling_mb "${target}") MB ceiling)? [y/N] " reply || true
    if [[ ! "${reply}" =~ ^[Yy]$ ]]; then
      log "INFO" "Profile switch cancelled by user."
      exit 0
    fi
  fi

  acquire_lock
  rotate_ops_logs

  log "INFO" "Writing Profile '${target}' settings to ${ENV_FILE}..."
  local line key val
  while IFS= read -r line; do
    [[ -z "${line}" ]] && continue
    key="${line%%=*}"
    val="${line#*=}"
    set_env_var "${key}" "${val}"
    export "${key}=${val}"
  done <<< "${pairs}"

  if [[ "${no_apply}" == "true" ]]; then
    log "INFO" "Updated ${ENV_FILE} to Profile '${target}' (--no-apply). Apply later with: sudo ./scripts/profile.sh switch ${target} --yes"
    return 0
  fi

  require_docker_access

  log "INFO" "Validating Docker Compose configuration for Profile '${target}'..."
  dc config -q >/dev/null

  log "INFO" "Reconciling containers for Profile '${target}' (stopping/removing disabled services)..."
  dc up -d --remove-orphans --wait

  local -a target_svcs=()
  local svc
  read -r -a target_svcs <<< "$(profile_expected_services "${target}")"
  for svc in "${target_svcs[@]}"; do
    wait_for_service_healthy "${svc}" 180 || die "Service '${svc}' failed to reach healthy/running state under Profile '${target}'."
  done

  if [[ ( "${target}" == "c" || "${prev_ref}" == "c" ) && -n "${pat}" ]]; then
    toggle_zitadel_login_v2_feature "${target}" "${pat}"
  fi

  if [[ "${skip_smoke}" != "true" && -x "${SCRIPT_DIR}/smoke-test.sh" ]]; then
    "${SCRIPT_DIR}/smoke-test.sh" --internal-only || die "Post-switch internal smoke test failed for Profile '${target}'."
  fi

  log "INFO" "Successfully switched active resource profile to '${target}'."
  echo ""
  cmd_status
}

SUBCMD="${1:-status}"
case "${SUBCMD}" in
  status)
    shift || true
    cmd_status "$@"
    ;;
  --short|--json)
    cmd_status "$@"
    ;;
  current)
    shift || true
    cmd_status --short
    ;;
  list|ls)
    cmd_list
    ;;
  switch|set|use)
    shift || true
    cmd_switch "$@"
    ;;
  -h|--help|help)
    usage
    ;;
  *)
    die "Unknown subcommand '${SUBCMD}'. Run '$0 --help' for usage."
    ;;
esac
