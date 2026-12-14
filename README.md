# eWapp Identity Platform (ZITADEL)

![eWapp Identity Platform — Central de Autenticación](docs/assets/01-hero-platform-overview.jpg)

**Central de Autenticación, Autorización (SSO / IAM) y Gobierno de Licencias de eWapp** (`auth.ewapp.com.ar`), diseñada para proveer identidad unificada, multi-tenancy y control de acceso tanto para **proyectos propios de eWapp (1st-Party)** como para **aplicaciones de terceros licenciadas por eWapp (3rd-Party / ISVs)**.

Construida sobre un stack Docker Compose endurecido de producción con **ZITADEL v4** (API + Login V2), **Traefik v3** (socketless file provider), y **PostgreSQL 17**, detrás de un reverse proxy **Host Nginx** que termina TLS.

---

## Suite de Documentación Completa

Consulta el **[Centro de Documentación (`docs/README.md`)](docs/README.md)** para rutas de lectura por rol, glosario y galería visual, o accede directamente a cada documento:

| Área | Documento | Descripción |
| :--- | :--- | :--- |
| **Funcional** | [Visión, Multi-Tenant y Modelo de Licenciamiento](docs/functional/01-vision-y-modelo-funcional.md) | Dominio IAM, *Project Grants* para terceros licenciados, actores, casos de uso `UC-01`..`UC-12` y matriz RF/RNF. |
| **Integración** | [Guía de Integración de Aplicaciones (1P y 3P)](docs/functional/02-guia-integracion-aplicaciones.md) | Flujos OIDC/PKCE/M2M/SAML, contrato de claims JWT, ejemplos TypeScript & Python, onboarding y rate limits. |
| **Arquitectura** | [Arquitectura Técnica y ADRs (`ADR-001`..`010`)](docs/technical/01-arquitectura-tecnica.md) | Diagramas C4, routing Nginx→Traefik→ZITADEL, límites de recursos, tuning PostgreSQL 17 y referencia `.env`. |
| **Memoria y Perfiles** | [Perfiles de Memoria (`A`/`B`/`C`/`Baseline`) e Infografías](docs/technical/05-perfiles-memoria-y-optimizacion-recursos.md) | 4 infografías comparativas (*Wins vs. Losses*), **Perfil A Low-RAM por defecto (`764 MB`)**, inspección y cambio en caliente con `scripts/profile.sh`. |
| **MFA Multicanal** | [Estrategia MFA (Google/Apple Auth, WhatsApp y SMS)](docs/technical/04-estrategia-mfa-multicanal-whatsapp-sms-totp.md) | Análisis económico (`+54`), TOTP Google/Apple, Passkeys, alternativas de arquitectura (sidecar HTTP WhatsApp-first + fallback SMS) y hoja de ruta en 4 etapas. |
| **Seguridad** | [Seguridad, Threat Model STRIDE y Hardening](docs/technical/02-seguridad-y-hardening.md) | Defensa en profundidad (6 capas), matriz de contenedores, custodia de `ZITADEL_MASTERKEY` y compliance. |
| **Operaciones** | [Manual SRE, Observabilidad, Runbooks y DR](docs/technical/03-operaciones-runbooks-y-dr.md) | Matriz de features administrables, scripts, Systemd Timers, Prometheus/Alertmanager y Runbooks `RB-01`..`RB-11`. |
| **Auditoría** | [Auditoría Integral Baseline (`EWAPP-IAM-AUD-2026-01`)](docs/audits/01-auditoria-integral-tecnica-seguridad-operativa.md) | Scorecard de madurez (**84.4/100** post-Ronda 1), 18 hallazgos forenses (`AUD-001`..`AUD-018`) y seguimiento. |
| **Escalabilidad** | [Plan Maestro de Escalabilidad (Fases 1 a 4)](docs/scalability/01-plan-escalabilidad-y-roadmap.md) | Modelado de capacidad (25k → >1M MAU), HA Zero-Downtime, motor de licencias, Kubernetes y *Scale Triggers*. |
| **Cambios** | [CHANGELOG.md](CHANGELOG.md) | Historial completo desde `v1.0.0`, notas de migración y política SemVer. |

---

## Tabla de Contenidos (Guía Rápida Operativa)

- [Arquitectura y Enrutamiento](#arquitectura-y-enrutamiento)
- [Perfiles de Memoria y Consumo de Recursos (Default: Perfil A)](#perfiles-de-memoria-y-consumo-de-recursos-default-perfil-a)
- [Servicios y Volúmenes](#servicios-y-volúmenes)
- [Controles de Seguridad y Hardening](#controles-de-seguridad-y-hardening)
- [Prerrequisitos](#prerrequisitos)
- [Inicio Rápido (Quick Start)](#inicio-rápido-quick-start)
- [Overlays Opcionales (Secretos y Observabilidad)](#overlays-opcionales-secretos-y-observabilidad)
- [Scripts de Operación y Mantenimiento](#scripts-de-operación-y-mantenimiento)
- [Automatización (Systemd Timers / Cron y Logrotate)](#automatización-systemd-timers--cron-y-logrotate)
- [Configuración ZITADEL como Código (Terraform)](#configuración-zitadel-como-código-terraform)
- [Estructura del Proyecto](#estructura-del-proyecto)

---

## Arquitectura y Enrutamiento

![Arquitectura Técnica de Producción](docs/assets/02-system-architecture.jpg)

```text
Internet ──HTTPS (443)──▶ Host Nginx (TLS, HSTS, rate limits, bloquea /debug/)
                             │
                             ▼ HTTP (127.0.0.1:8080)
                       Traefik (proxy:8080, file provider — sin docker.sock)
                         ├── /                 (prio 400, rewrite ─▶ /ui/v2/login/) ─▶ zitadel-login:3000
                         ├── /ui/v2/login*     (prio 250, headers + rate limit)     ─▶ zitadel-login:3000
                         ├── /api*             (prio 200, strip /api + headers)     ─▶ zitadel-api:8080 (h2c)
                         └── /* (OIDC/SAML/gRPC, prio 100, excluye /debug/metrics)  ─▶ zitadel-api:8080 (h2c)
                                                                                          │
                                                                                          ▼
                                                                                    postgres:5432
```

- **Terminación TLS:** Host Nginx gestiona HTTPS en `:443` (plantilla en [nginx/auth.ewapp.com.ar.conf.example](nginx/auth.ewapp.com.ar.conf.example)) y hace proxy hacia Traefik en `127.0.0.1:8080`.
- **Traefik Socketless:** carga rutas desde [traefik/dynamic.yml](traefik/dynamic.yml) con expansión Go template (`{{ env "ZITADEL_DOMAIN" }}`), con **cero acceso** a `/var/run/docker.sock`. Las métricas internas de Prometheus se exponen únicamente en `:8082` dentro de la red Docker.
- **Compartición Non-Root de Bootstrap PAT:** `bootstrap-init` inicializa permisos `${ZITADEL_UID}:${ZITADEL_GID}` (`1000:1000`) en `zitadel-bootstrap`; `zitadel-api` escribe `login-client.pat` (`rw`) y `zitadel-login` lo lee (`ro`) con el mismo UID/GID no privilegiado.

---

## Perfiles de Memoria y Consumo de Recursos (Default: Perfil A)

El proyecto arranca por defecto en **Perfil A (`Tuned Core — Balanced Low-RAM`)** y permite inspeccionar o cambiar de perfil en caliente en producción con `./scripts/profile.sh`. Las 4 infografías comparativas (*Wins vs. Losses*) y el Runbook `RB-13` se documentan en [docs/technical/05-perfiles-memoria-y-optimizacion-recursos.md](docs/technical/05-perfiles-memoria-y-optimizacion-recursos.md):

| Perfil | Contenedores | Techo `mem_limit` | RAM Real Estimada (RSS) | Qué Conserva / Qué Sacrifica |
| :--- | :---: | :---: | :---: | :--- |
| **`a` *(Default)*** | **5** | **`764 MB`** (`-80%`) | **`~360 – 470 MB`** | **100% Auth, Consola, Login V2, Traefik y `mail-relay` HTTPS Brevo.** Desactiva Prometheus/Alertmanager y acota heaps Go/V8, pools PG (`32MB` buffers) y healthchecks (`60s`). |
| **`b`** | **3** | **`652 MB`** (`-83%`) | **`~280 – 370 MB`** | Conserva Login V2; elimina `proxy` (Traefik) y `mail-relay` (requiere `grpc_pass` directo en Host Nginx con plantilla `profile-b`). |
| **`c`** | **2** | **`400 MB`** (`-89%`) | **`~185 – 250 MB`** | *Zero-Moment Ultra-Minimal:* solo `postgres` + `zitadel-api` usando **Login V1 integrado** (`/ui/login`), sin Node.js/Python ni correo saliente por defecto. |
| **`baseline`** | **9** | `3,776 MB` | `~1,050 – 1,650 MB` | Topología enterprise completa (`1g` PG/API, `100` conns) + Prometheus, Alertmanager, `postgres-exporter` y `blackbox-exporter`. |

```bash
./scripts/profile.sh                           # Ver qué perfil está corriendo y cuánta RAM usa cada contenedor
./scripts/profile.sh --short                   # Resumen de 1 línea (RUNNING / CONFIGURED / SYNC / RSS / LIMIT)
./scripts/profile.sh list                      # Listar los 4 perfiles y sus trade-offs
./scripts/profile.sh switch b --dry-run        # Previsualizar cambio de perfil sin modificar nada
sudo ./scripts/profile.sh switch a --yes       # Aplicar cambio de perfil en caliente en producción
```

---

## Servicios y Volúmenes

| Componente | Imagen (default en `.env.example`) | Rol | Healthcheck / Ciclo de Vida |
| :--- | :--- | :--- | :--- |
| `bootstrap-init` | `alpine:3.21` | Inicializador one-shot de UID/GID en `zitadel-bootstrap` | Sale `0` (`service_completed_successfully`) |
| `proxy` | `traefik:v3.6.8` | Router L7 interno socketless (`127.0.0.1:8080 -> :8080`) | `traefik healthcheck --ping` |
| `zitadel-api` | `ghcr.io/zitadel/zitadel:v4.13.0` | Core ZITADEL API, OIDC/SAML, gRPC (`--masterkeyFromEnv`) | `/app/zitadel ready` |
| `zitadel-login` | `ghcr.io/zitadel/zitadel-login:v4.13.0` | Interfaz Next.js Login V2 (`/ui/v2/login`) | `node /app/healthcheck.mjs http://localhost:3000/ui/v2/login/healthy` |
| `mail-relay` | `python:3.12.16-alpine` | Sidecar SMTP interno → Brevo API v3 / Brevo SMTP / SMTP genérico / Log (`MAIL_PROVIDER`) | `GET http://127.0.0.1:8025/healthz` |
| `postgres` | `postgres:17.2-alpine` | Base relacional EventStore/Proyecciones (`--data-checksums`) | `pg_isready -d "$POSTGRES_DB" -U "$POSTGRES_ADMIN_USER"` |

- **Red:** `zitadel` (bridge interna compartida por todos los servicios).
- **Volúmenes nombrados:**
  - `postgres-data` (`/var/lib/postgresql/data`): almacenamiento persistente PostgreSQL.
  - `zitadel-bootstrap` (`/zitadel/bootstrap`): volumen compartido para `login-client.pat`.

---

## Controles de Seguridad y Hardening

- **Sin masterkey en argumentos CLI:** `zitadel-api` usa `--masterkeyFromEnv` por defecto (o `--masterkeyFile /run/secrets/zitadel_masterkey` vía `docker-compose.secrets.yml`).
- **Separación de roles PostgreSQL:** `POSTGRES_ADMIN_USER` para inicialización/migraciones/backups; `ZITADEL_DB_USER` (`zitadel`) para consultas runtime (fallback automático si no está definido en `.env` legados).
- **Reverse proxy sin socket Docker:** Traefik corre como `65534:65534` (`nobody`) con `cap_drop: [ALL]` y `read_only: true`.
- **Contenedores endurecidos:** `no-new-privileges:true`, `cap_drop: [ALL]`, `read_only: true` (con `tmpfs noexec,nosuid`), `mem_limit`, `cpus` y `pids_limit`.
- **Backups cifrados y verificados:** cifrado asimétrico opcional con `age` (`BACKUP_AGE_RECIPIENT`), checksums SHA-256 en `.meta` y verificación de compatibilidad `zitadel_version` antes de restaurar.
- **Aislamiento de métricas:** `/debug/metrics` bloqueado tanto en Nginx (`403`) como en Traefik (`404`), accesible solo en la red Docker interna.

---

## Prerrequisitos

- **SO:** Ubuntu 24.04 (o host Linux compatible con `systemd` o `cron`, `flock`, `logrotate`).
- **Docker** y **Docker Compose v2** (`docker compose`).
- **Host Nginx** configurado a partir de [nginx/auth.ewapp.com.ar.conf.example](nginx/auth.ewapp.com.ar.conf.example).
- **Herramientas CLI recomendadas:** `curl`, `gzip`, `openssl`, `python3`, `flock`, `age` (backups cifrados), `rclone` (copia offsite).

---

## Inicio Rápido (Quick Start)

1. **Crear y configurar `.env`:**
   ```bash
   cp .env.example .env
   chmod 600 .env
   ```
   Reemplazar todos los placeholders en `.env`:
   - `ZITADEL_MASTERKEY`: clave maestra de **exactamente 32 caracteres** (`openssl rand -hex 16`). **Guardar una copia offline segura — sin ella, los dumps no pueden descifrar secretos de ZITADEL.**
   - `POSTGRES_ADMIN_PASSWORD` y `ZITADEL_DB_PASSWORD`.
   - `MAIL_PROVIDER` (`brevo` [API v3 HTTPS], `brevo-smtp`, `smtp` genérico o `log`), `MAIL_SENDER_ADDRESS`, `MAIL_SENDER_NAME` y las credenciales del provider elegido (`BREVO_API_KEY`, `BREVO_SMTP_*` o `SMTP_*`).
   - Recomendado: `BACKUP_AGE_RECIPIENT` (`age-keygen -o backup-key.txt`, conservar clave privada offline y colocar solo la pública `age1...` en `.env`).

2. **Ejecutar diagnóstico preflight:**
   ```bash
   chmod +x scripts/*.sh
   ./scripts/doctor.sh
   ```

3. **Configurar Host Nginx:**
   Usar [nginx/auth.ewapp.com.ar.conf.example](nginx/auth.ewapp.com.ar.conf.example), configurar certificados TLS y recargar Nginx.

4. **Iniciar la plataforma y validar extremo a extremo:**
   ```bash
   docker compose up -d --wait
   ./scripts/smoke-test.sh
   ```

---

## Overlays Opcionales (Secretos y Observabilidad)

### Masterkey como Archivo Secreto (`docker-compose.secrets.yml`)

```bash
mkdir -p secrets && chmod 700 secrets
printf '%s' "$(openssl rand -hex 16)" > secrets/zitadel_masterkey
chown 1000:1000 secrets/zitadel_masterkey && chmod 400 secrets/zitadel_masterkey
# Configurar en .env:
#   COMPOSE_FILE=docker-compose.yml:docker-compose.secrets.yml
#   ZITADEL_MASTERKEY_HOST_FILE=./secrets/zitadel_masterkey
docker compose up -d --wait
```

### Observabilidad y Tracing (`docker-compose.observability.yml`)

Levanta Prometheus (`127.0.0.1:9090`), Alertmanager (`127.0.0.1:9093`), Blackbox Exporter (probe `zitadel-login`), `postgres-exporter` (rol mínimo `pg_monitor` aprovisionado con `./scripts/setup-db-exporter-role.sh`), 7 reglas en [observability/alerts.yml](observability/alerts.yml), activa métricas Prometheus en `zitadel-api` y opcionalmente levanta OpenTelemetry Collector:

```bash
# 1. Aprovisionar rol mínimo pg_monitor para postgres-exporter (recomendado)
sudo ./scripts/setup-db-exporter-role.sh
# 2. Configurar webhook destino en observability/alertmanager.yml y levantar stack
docker compose -f docker-compose.yml -f docker-compose.observability.yml --profile observability up -d
# Incluyendo OpenTelemetry Collector:
docker compose -f docker-compose.yml -f docker-compose.observability.yml --profile observability --profile tracing up -d
```

---

## Scripts de Operación y Mantenimiento

Todos los scripts cargan `scripts/_common.sh`, coordinan concurrencia mediante `flock` (`.ops.lock`) y escriben logs en `${OPS_LOG_DIR}/ewapp-identity.log`. Detalle completo y runbooks en [docs/technical/03-operaciones-runbooks-y-dr.md](docs/technical/03-operaciones-runbooks-y-dr.md).

| Script | Uso | Propósito |
| :--- | :--- | :--- |
| `scripts/profile.sh` | `./scripts/profile.sh [status\|list\|switch <a\|b\|c\|baseline>]` | Inspecciona el perfil activo en `.env` vs Docker (con RSS real por contenedor y detección de `DRIFT`) y conmuta perfiles de memoria en producción. |
| `scripts/doctor.sh` | `./scripts/doctor.sh [--skip-mail\|--skip-smtp] [--skip-docker]` | Preflight de solo lectura (perfil activo, permisos `.env`, masterkey 32 chars, admin bootstrap, vigencia PAT, rol exporter, compose config, `MAIL_PROVIDER` + conectividad upstream, higiene backups). |
| `scripts/test-mail.sh` | `./scripts/test-mail.sh [--status] <dest@email>` | Verifica `/healthz` del sidecar `mail-relay` y envía un correo de prueba E2E usando el `MAIL_PROVIDER` activo en `.env`. |
| `scripts/configure-zitadel-mail.sh` | `ZITADEL_PAT=<pat> ./scripts/configure-zitadel-mail.sh [--test <email>]` | Vincula idempotentemente una instancia **ya inicializada** de ZITADEL al sidecar `mail-relay:2525` vía Admin API. |
| `scripts/smoke-test.sh` | `./scripts/smoke-test.sh [--internal-only\|--external-only]` | Pruebas sintéticas de OIDC discovery (JSON), JWKS (`/oauth/v2/keys`), `/debug/ready`, Login V2 health, aislamiento `/debug/metrics` y expiración TLS. |
| `scripts/setup-db-exporter-role.sh` | `sudo ./scripts/setup-db-exporter-role.sh` | Aprovisiona idempotentemente el rol mínimo `pg_monitor` (`POSTGRES_EXPORTER_USER`) para `postgres-exporter`. |
| `scripts/backup.sh` | `sudo ./scripts/backup.sh [--tag daily\|pre-update\|manual]` | `pg_dump -F c` verificado, cifrado `age` opcional, `.meta` SHA-256, retención escalonada y sync `rclone`. |
| `scripts/restore.sh` | `sudo ./scripts/restore.sh [--yes] [--identity <key>] [--allow-version-mismatch] <file>` | Verifica SHA-256 y `zitadel_version`, descifra `.dump.age`, restaura base y ejecuta smoke test interno. |
| `scripts/test-restore.sh` | `sudo ./scripts/test-restore.sh [--identity <key>] [file]` | Simulacro DR automatizado en contenedor `postgres` efímero aislado (`--network none`) sin tocar producción. |
| `scripts/update.sh` | `sudo ./scripts/update.sh [--check] [--dry-run] [--auto] [--allow-major] [--version vX.Y.Z]` | Actualizador seguro de ZITADEL con `GITHUB_TOKEN`, aviso de Traefik, backup previo, migraciones, smoke test y rollback. |
| `scripts/maintain.sh` | `sudo ./scripts/maintain.sh` | Health + smoke test, `VACUUM (ANALYZE)` online, poda acotada (`DOCKER_PRUNE_SCOPE=project`) y alertas de disco. |

---

## Automatización (Systemd Timers / Cron y Logrotate)

```bash
./scripts/install-automation.sh --dry-run                       # Previsualizar unidades systemd y logrotate
sudo ./scripts/install-automation.sh                            # Instalar systemd timers + logrotate
sudo ./scripts/install-automation.sh --with-dr-drill            # Incluir simulacro mensual de DR
sudo ./scripts/install-automation.sh --mode cron                # Alternativa legacy /etc/cron.d
```

Programación por defecto:
- **Diario `02:30 UTC`:** `backup.sh --tag daily`
- **Semanal (domingo `03:30 UTC`):** `update.sh --check` (aviso seguro por webhook; pasar `--auto-update` solo si se desean upgrades desatendidos)
- **Semanal (domingo `04:30 UTC`):** `maintain.sh`
- **Mensual (día 1 `05:00 UTC`, con `--with-dr-drill`):** `test-restore.sh`

---

## Configuración ZITADEL como Código (Terraform)

Consulta [terraform/README.md](terraform/README.md) para el starter declarativo que gestiona Organización, políticas de contraseña/lockout, Proyecto, Roles y Aplicación OIDC PKCE con el proveedor oficial `zitadel/zitadel`.

---

## Estructura del Proyecto

```text
.
├── .env.example                            # Plantilla de entorno (copiar a .env; en .gitignore)
├── .github/workflows/ci.yml                # CI: ShellCheck, Compose config, YAML lint, dry-run & Gitleaks
├── .gitignore                              # Excluye .env, secrets/, backups/, logs/, estado Terraform
├── CHANGELOG.md                            # Historial SemVer de cambios y notas de migración
├── README.md                               # Introducción, índice documental y Quick Start
├── docker-compose.yml                      # Stack core (Perfil A default, 764 MB): Traefik v3 + ZITADEL + Login V2 + mail-relay + PG 17
├── docker-compose.profile-b.yml            # Overlay Perfil B (Lean, 652 MB, 3 contenedores: sin Traefik ni mail-relay)
├── docker-compose.profile-c.yml            # Overlay Perfil C (Zero-Moment, 400 MB, 2 contenedores: solo postgres + zitadel-api Login V1)
├── docker-compose.secrets.yml              # Overlay opcional de masterkey vía Docker secret
├── docker-compose.observability.yml        # Overlay Perfil Baseline / Observabilidad: Prometheus + Alertmanager + Exporters + OTel
├── mail-relay/                             # Sidecar SMTP interno seleccionable por MAIL_PROVIDER (Brevo API/SMTP/SMTP/Log) + tests
├── docs/
│   ├── README.md                           # Centro de Documentación (rutas por rol + glosario)
│   ├── assets/                             # 10 diagramas e infografías arquitectónicas de alta resolución (.jpg)
│   ├── functional/
│   │   ├── 01-vision-y-modelo-funcional.md # Visión, multi-tenant y modelo de licenciamiento 1P/3P
│   │   └── 02-guia-integracion-aplicaciones.md # Guía OIDC/PKCE/M2M/SAML + ejemplos TS/Python
│   ├── technical/
│   │   ├── 01-arquitectura-tecnica.md      # C4, topología, routing, Postgres tuning, .env y ADRs
│   │   ├── 02-seguridad-y-hardening.md     # Defensa en profundidad, STRIDE, secretos y compliance
│   │   ├── 03-operaciones-runbooks-y-dr.md # Manual SRE, matriz admin, observabilidad y Runbooks RB-01..RB-13
│   │   ├── 04-estrategia-mfa-multicanal-whatsapp-sms-totp.md # Estrategia económica 2FA/MFA (Google/Apple, WhatsApp, SMS) y etapas
│   │   └── 05-perfiles-memoria-y-optimizacion-recursos.md # 4 infografías de memoria (Perfiles A/B/C/Baseline), comparativa y RB-13
│   ├── audits/
│   │   └── 01-auditoria-integral-tecnica-seguridad-operativa.md # Auditoría baseline (18 hallazgos + plan 30/60/90d)
│   └── scalability/
│       └── 01-plan-escalabilidad-y-roadmap.md # Capacidad, cuellos de botella, roadmap 4 fases y Scale Triggers
├── nginx/
│   ├── auth.ewapp.com.ar.conf.example      # Plantilla Host Nginx TLS/HTTP2/rate-limit (Perfiles A y Baseline)
│   ├── auth.ewapp.com.ar.profile-b.conf.example # Plantilla Host Nginx directa grpc_pass + Login V2 (Perfil B)
│   └── auth.ewapp.com.ar.profile-c.conf.example # Plantilla Host Nginx directa 100% grpc_pass + alias health (Perfil C)
├── observability/
│   ├── alertmanager.yml                    # Enrutamiento de alertas críticas/warning vía webhook
│   ├── alerts.yml                          # 7 reglas de alerta Prometheus (API, Login, Traefik, Postgres)
│   ├── blackbox.yml                        # Módulo HTTP 2xx para sondeo de Login V2
│   ├── otel-collector.yml                  # Configuración mínima OpenTelemetry Collector
│   └── prometheus.yml                      # Scrape interno + Alertmanager + Blackbox Exporter
├── scripts/                                # Automatización, backup/restore, DR drill, doctor, smoke-test, update
├── terraform/                              # IaC declarativo de ZITADEL (org, políticas, proyecto, roles, OIDC)
└── traefik/
    └── dynamic.yml                         # Enrutamiento socketless Traefik v3, headers y rate limits
```
