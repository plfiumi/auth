# eWapp Identity Platform (ZITADEL)

Production-ready, hardened Docker Compose deployment stack for the **eWapp Identity Platform**, powered by **ZITADEL v4** (API + Login V2), **Traefik v3** (socketless file provider), and **PostgreSQL 17**, designed to sit behind a host **Nginx** reverse proxy that terminates TLS.

---

## Table of Contents

- [Architecture & Request Routing](#architecture--request-routing)
- [Services & Volumes](#services--volumes)
- [Security & Hardening Highlights](#security--hardening-highlights)
- [Prerequisites](#prerequisites)
- [Quick Start](#quick-start)
- [Optional Overlays (Secrets & Observability)](#optional-overlays-secrets--observability)
- [Operations & Maintenance Scripts](#operations--maintenance-scripts)
- [Automated Scheduling (Systemd Timers / Cron & Logrotate)](#automated-scheduling-systemd-timers--cron--logrotate)
- [ZITADEL Configuration as Code (Terraform)](#zitadel-configuration-as-code-terraform)
- [Project Structure](#project-structure)

---

## Architecture & Request Routing

```text
Internet ──HTTPS (443)──▶ Host Nginx (TLS, HSTS, rate limits, blocks /debug/)
                             │
                             ▼ HTTP (127.0.0.1:8080)
                       Traefik (proxy:8080, file provider — no docker.sock)
                         ├── /                 (prio 400, rewrite ─▶ /ui/v2/login/) ─▶ zitadel-login:3000
                         ├── /ui/v2/login*     (prio 250, headers + rate limit)     ─▶ zitadel-login:3000
                         ├── /api*             (prio 200, strip /api + headers)     ─▶ zitadel-api:8080 (h2c)
                         └── /* (OIDC/SAML/gRPC, prio 100, excludes /debug/metrics) ─▶ zitadel-api:8080 (h2c)
                                                                                          │
                                                                                          ▼
                                                                                    postgres:5432
```

- **TLS Termination**: Host Nginx handles HTTPS on port `443` (template in [nginx/auth.ewapp.com.ar.conf.example](nginx/auth.ewapp.com.ar.conf.example)) and proxies to Traefik on `127.0.0.1:8080`.
- **Socketless Traefik**: Traefik loads dynamic routes from [traefik/dynamic.yml](traefik/dynamic.yml) with Go template env expansion (`{{ env "ZITADEL_DOMAIN" }}`), requiring **zero access** to `/var/run/docker.sock`. Internal Prometheus metrics are served on `:8082` only inside the Docker network.
- **Bootstrap PAT Sharing (Non-Root)**: `bootstrap-init` runs once to set `${ZITADEL_UID}:${ZITADEL_GID}` (`1000:1000`) permissions on `zitadel-bootstrap`; `zitadel-api` writes `login-client.pat` (`rw`) and `zitadel-login` reads it (`ro`) as the same non-root UID/GID.

---

## Services & Volumes

| Component | Image (default in `.env.example`) | Role | Healthcheck / Lifecycle |
| :--- | :--- | :--- | :--- |
| `bootstrap-init` | `alpine:3.21` | One-shot UID/GID initializer for `zitadel-bootstrap` | Exits `0` (`service_completed_successfully`) |
| `proxy` | `traefik:v3.6.8` | Socketless internal L7 router (`127.0.0.1:8080 -> :8080`) | `traefik healthcheck --ping` |
| `zitadel-api` | `ghcr.io/zitadel/zitadel:v4.13.0` | Core ZITADEL API, OIDC/SAML, gRPC (`--masterkeyFromEnv`) | `/app/zitadel ready` |
| `zitadel-login` | `ghcr.io/zitadel/zitadel-login:v4.13.0` | Next.js Login V2 UI (`/ui/v2/login`) | `node /app/healthcheck.mjs http://localhost:3000/ui/v2/login/healthy` |
| `postgres` | `postgres:17.2-alpine` | Primary relational database (tuned + `--data-checksums`) | `pg_isready -d "$POSTGRES_DB" -U "$POSTGRES_ADMIN_USER"` |

- **Network**: `zitadel` (bridge network shared by all services).
- **Named Volumes**:
  - `postgres-data` (`/var/lib/postgresql/data`): Persistent PostgreSQL data directory.
  - `zitadel-bootstrap` (`/zitadel/bootstrap`): Shared bootstrap volume for `login-client.pat`.

---

## Security & Hardening Highlights

- **No masterkey in CLI arguments**: `zitadel-api` uses `--masterkeyFromEnv` by default (or `--masterkeyFile /run/secrets/zitadel_masterkey` via `docker-compose.secrets.yml`).
- **Separated PostgreSQL roles**: `POSTGRES_ADMIN_USER` is used for initialization/migrations/backups; `ZITADEL_DB_USER` (`zitadel`) is used for day-to-day runtime queries (automatically falls back to `POSTGRES_ADMIN_USER` if unset in legacy `.env` files).
- **Socketless reverse proxy**: Traefik does not mount `/var/run/docker.sock` and runs as `65534:65534` (`nobody`) with `cap_drop: [ALL]` and `read_only: true`.
- **Container hardening**: All services enforce `no-new-privileges:true`, `cap_drop: [ALL]`, `read_only: true` (with explicit `tmpfs`), `mem_limit`, `cpus`, and `pids_limit`.
- **Encrypted, verified backups**: Optional asymmetric `age` encryption (`BACKUP_AGE_RECIPIENT`), SHA-256 checksums in `.meta`, and ZITADEL version compatibility verification before restore.
- **Metrics isolation**: `/debug/metrics` is blocked in both Nginx (`403`) and Traefik (`404`) and only reachable on the internal Docker network.

---

## Prerequisites

- **OS**: Ubuntu 24.04 (or compatible Linux host with `systemd` or `cron`, `flock`, `logrotate`).
- **Docker** & **Docker Compose v2** (`docker compose`).
- **Host Nginx** configured from [nginx/auth.ewapp.com.ar.conf.example](nginx/auth.ewapp.com.ar.conf.example).
- **Optional CLI tools**: `curl`, `gzip`, `openssl`, `python3`, `flock`, `age` (encrypted backups), `rclone` (offsite backup sync).

---

## Quick Start

1. **Create and configure `.env`**:
   ```bash
   cp .env.example .env
   chmod 600 .env
   ```
   Replace all placeholder secrets in `.env`:
   - `ZITADEL_MASTERKEY`: **Exact 32-character** master key (`openssl rand -hex 16`). **Store an offline copy safely — without it, database dumps cannot decrypt ZITADEL secrets.**
   - `POSTGRES_ADMIN_PASSWORD` and `ZITADEL_DB_PASSWORD`.
   - `SMTP_USER`, `SMTP_PASSWORD`, and sender details.
   - Optional: `BACKUP_AGE_RECIPIENT` (`age-keygen -o backup-key.txt`, keep private key offline, put public `age1...` in `.env`).

2. **Run preflight diagnostics**:
   ```bash
   chmod +x scripts/*.sh
   ./scripts/doctor.sh
   ```

3. **Configure Host Nginx**:
   Use [nginx/auth.ewapp.com.ar.conf.example](nginx/auth.ewapp.com.ar.conf.example) as a starting point, configure TLS certificates, and reload Nginx.

4. **Start the stack and verify end-to-end**:
   ```bash
   docker compose up -d --wait
   ./scripts/smoke-test.sh
   ```

---

## Optional Overlays (Secrets & Observability)

### File-based Masterkey (`docker-compose.secrets.yml`)
Mount `ZITADEL_MASTERKEY` as a `0400` Docker secret file instead of an environment variable:
```bash
mkdir -p secrets && chmod 700 secrets
printf '%s' "$(openssl rand -hex 16)" > secrets/zitadel_masterkey
chmod 400 secrets/zitadel_masterkey
# Set in .env:
#   COMPOSE_FILE=docker-compose.yml:docker-compose.secrets.yml
#   ZITADEL_MASTERKEY_HOST_FILE=./secrets/zitadel_masterkey
docker compose up -d --wait
```

### Observability (`docker-compose.observability.yml`)
Starts Prometheus (bound only to `127.0.0.1:9090`), `postgres-exporter`, preconfigured alert rules ([observability/alerts.yml](observability/alerts.yml)), and an optional OpenTelemetry Collector:
```bash
docker compose -f docker-compose.yml -f docker-compose.observability.yml --profile observability up -d
# With OTel trace collector:
docker compose -f docker-compose.yml -f docker-compose.observability.yml --profile observability --profile tracing up -d
```

---

## Operations & Maintenance Scripts

All scripts source `scripts/_common.sh`, parse `.env`, coordinate concurrency with `flock` (`.ops.lock`), and log to `${OPS_LOG_DIR}/ewapp-identity.log`.

| Script | Usage | Purpose |
| :--- | :--- | :--- |
| `scripts/doctor.sh` | `./scripts/doctor.sh [--skip-smtp] [--skip-docker]` | Read-only preflight checks (`.env` perms, 32-char masterkey, placeholders, compose config, SMTP TCP probe, backup hygiene). |
| `scripts/smoke-test.sh` | `./scripts/smoke-test.sh [--internal-only\|--external-only]` | Synthetic checks against OIDC discovery, `/debug/ready`, Login V2 health, metrics isolation, and TLS cert expiration. |
| `scripts/backup.sh` | `sudo ./scripts/backup.sh [--tag daily\|pre-update\|manual]` | Verified `pg_dump -F c`, optional `age` encryption, SHA-256 `.meta`, tiered retention, and optional `rclone` offsite copy. |
| `scripts/restore.sh` | `sudo ./scripts/restore.sh [--yes] [--identity <key>] [--allow-version-mismatch] <file>` | Verifies SHA-256 and `zitadel_version` compatibility, decrypts `.dump.age` if needed, validates archive, restores DB, and runs internal smoke test. |
| `scripts/test-restore.sh` | `sudo ./scripts/test-restore.sh [--identity <key>] [file]` | Automated DR drill: restores the newest (or given) backup into an isolated ephemeral `postgres` container and verifies tables/events without touching production. |
| `scripts/update.sh` | `sudo ./scripts/update.sh [--check] [--dry-run] [--auto] [--allow-major] [--version vX.Y.Z]` | Safe ZITADEL updater with `GITHUB_TOKEN` support, Traefik update advisory, pre-update backup, migrations, post-upgrade smoke test, and automatic rollback. |
| `scripts/maintain.sh` | `sudo ./scripts/maintain.sh` | Service health + smoke test, online `VACUUM (ANALYZE)`, scoped Docker image pruning (`DOCKER_PRUNE_SCOPE=project` keeps active + 1 rollback tag), and disk usage alerts. |

---

## Automated Scheduling (Systemd Timers / Cron & Logrotate)

Install **systemd timers** (recommended — captures output in `journald` and triggers webhook alerts via `OnFailure=`) or legacy **cron**:

```bash
./scripts/install-automation.sh --dry-run                       # Preview systemd units & logrotate
sudo ./scripts/install-automation.sh                            # Install systemd timers + logrotate
sudo ./scripts/install-automation.sh --with-dr-drill            # Include monthly DR restore drill
sudo ./scripts/install-automation.sh --mode cron                # Use legacy /etc/cron.d instead
```

Default schedule:
- **Daily at `02:30 UTC`**: `backup.sh --tag daily`
- **Weekly on Sunday at `03:30 UTC`**: `update.sh --auto`
- **Weekly on Sunday at `04:30 UTC`**: `maintain.sh`
- **Monthly on the 1st at `05:00 UTC`** *(optional `--with-dr-drill`)*: `test-restore.sh`

---

## ZITADEL Configuration as Code (Terraform)

See [terraform/README.md](terraform/README.md) for a declarative starter managing Organization, password/lockout policies, Project, Roles, and an OIDC PKCE Web Application using the official `zitadel/zitadel` Terraform provider.

---

## Project Structure

```text
.
├── .env.example                            # Environment template (copy to .env; gitignored)
├── .github/workflows/ci.yml                # ShellCheck, compose config, YAML lint & Gitleaks CI
├── .gitignore                              # Excludes .env, secrets/, backups/, logs/, Terraform state
├── docker-compose.yml                      # Hardened Traefik + ZITADEL API + Login V2 + PostgreSQL
├── docker-compose.secrets.yml              # Optional file-based masterkey secret overlay
├── docker-compose.observability.yml        # Optional Prometheus + Postgres Exporter + OTel Collector
├── nginx/
│   └── auth.ewapp.com.ar.conf.example      # Hardened Host Nginx TLS/HTTP2/rate-limit template
├── observability/
│   ├── alerts.yml                          # Prometheus alert rules
│   ├── otel-collector.yml                  # Minimal OpenTelemetry Collector config
│   └── prometheus.yml                      # Internal scrape config (ZITADEL, Traefik, Postgres)
├── scripts/
│   ├── _common.sh                          # Env loader, flock, logging, checksums, compose wrapper
│   ├── backup.sh                           # Verified backups with optional age encryption & SHA-256
│   ├── doctor.sh                           # Read-only preflight and configuration diagnostics
│   ├── install-automation.sh               # Systemd timers (or cron) + logrotate installer
│   ├── maintain.sh                         # Health, smoke test, VACUUM ANALYZE, scoped prune, disk
│   ├── restore.sh                          # Checksum/version-checked restore (.dump & .dump.age)
│   ├── smoke-test.sh                       # Internal/external synthetic OIDC, login & TLS checks
│   ├── test-restore.sh                     # Automated ephemeral DR restore drill
│   └── update.sh                           # Automated ZITADEL updater with dry-run & rollback
├── terraform/                              # Declarative ZITADEL org/policies/project/OIDC IaC
└── traefik/
    └── dynamic.yml                         # Socketless Traefik v3 routing, headers & rate limits
```
