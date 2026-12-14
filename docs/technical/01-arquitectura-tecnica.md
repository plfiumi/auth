# Arquitectura Técnica del Sistema y Decisiones de Diseño (ADRs)

> **Sistema:** eWapp Identity Platform (`auth.ewapp.com.ar`)  
> **Stack Core:** Host Nginx → Traefik v3.6.8 (socketless) → ZITADEL v4.13.0 (API + Login V2) → PostgreSQL 17.2  
> **Overlays opcionales:** `docker-compose.secrets.yml` (masterkey en archivo secreto) y `docker-compose.observability.yml` (Prometheus, Postgres Exporter, OTel Collector)  
> **Commit de referencia:** `ef43b15` (rama `main`)

![Arquitectura Técnica de Producción](../assets/02-system-architecture.jpg)

---

## 1. Vista Arquitectónica (Modelo C4)

### 1.1 Nivel 1 — Diagrama de Contexto

```mermaid
flowchart TB
    Users["Usuarios Finales<br/>(B2C eWapp + Clientes B2B)"]
    Admins["Operadores & IAM Owners<br/>(Consola + Terraform + SSH)"]
    Apps1P["Apps Propias eWapp<br/>(Web, Mobile, APIs)"]
    Apps3P["Apps de Terceros Licenciadas<br/>(ISVs / Partners)"]

    Hub["eWapp Identity Platform<br/>auth.ewapp.com.ar<br/>(ZITADEL v4 + Login V2)"]

    SMTP["Proveedor de Correo<br/>(Brevo API v3 HTTPS :443<br/>o SMTP :587 vía mail-relay)"]
    Offsite["Storage Offsite<br/>(rclone S3/GCS/B2)"]
    Webhook["Canal de Alertas<br/>(Slack / Discord / ntfy)"]
    GitHub["GitHub Releases API<br/>(Chequeo de versiones)"]

    Users -->|HTTPS 443| Hub
    Apps1P -->|OIDC / OAuth 2.1 / JWKS| Hub
    Apps3P -->|OIDC / SAML 2.0 / M2M| Hub
    Admins -->|gRPC / Terraform / SSH| Hub
    Hub -->|HTTPS :443 / STARTTLS :587| SMTP
    Hub -->|Backups cifrados age| Offsite
    Hub -->|JSON Webhook| Webhook
    Hub -->|HTTPS API| GitHub
```

### 1.2 Nivel 2 — Topología de Contenedores y Red

Toda la pila corre en un host Linux (Ubuntu 24.04) sobre Docker Compose v2 (`name: zitadel`), aislada en la red bridge interna `zitadel`, sin exponer PostgreSQL, ZITADEL API, ZITADEL Login ni Prometheus a Internet:

```mermaid
flowchart LR
    Internet((Internet)) -->|HTTPS :443| Nginx["Host Nginx<br/>TLS 1.2/1.3, HSTS,<br/>Rate Limit, Bloqueo /debug/"]
    Nginx -->|HTTP 127.0.0.1:8080| Traefik["proxy<br/>traefik:v3.6.8<br/>UID 65534 | Read-Only<br/>Sin docker.sock"]

    subgraph DockerNet["Red Bridge Docker: zitadel"]
        Traefik -->|HTTP :3000<br/>/ y /ui/v2/login*| Login["zitadel-login<br/>Next.js Login V2<br/>UID 1000:1000"]
        Traefik -->|h2c :8080<br/>/api y /*| API["zitadel-api<br/>ZITADEL v4.13.0<br/>UID 1000:1000"]
        Login <-->|HTTP :8080<br/>PAT auth| API
        API <-->|TCP :5432<br/>Admin + Runtime Role| PG[("postgres<br/>postgres:17.2-alpine<br/>--data-checksums")]

        Boot["bootstrap-init<br/>alpine:3.21<br/>One-shot UID/GID"] -.->|chown 1000:1000| VolBoot[("Vol: zitadel-bootstrap<br/>login-client.pat")]
        API -.->|rw| VolBoot
        Login -.->|ro| VolBoot
        PG -.->|rw| VolPG[("Vol: postgres-data")]

        subgraph Obs["Overlay Opcional: Observability & Tracing"]
            Prom["prometheus:v3.2.1<br/>127.0.0.1:9090"]
            PGExp["postgres-exporter:v0.16.0<br/>:9187"]
            OTel["otel-collector:0.120.0<br/>:4317 / :4318"]
        end

        Prom -.->|/debug/metrics :8080| API
        Prom -.->|/metrics :8082| Traefik
        Prom -.->|:9187| PGExp
        PGExp -.->|:5432| PG
        API -.->|OTLP gRPC| OTel
        Login -.->|OTLP gRPC| OTel
    end
```

---

## 2. Inventario de Servicios, Recursos y Volúmenes

### 2.1 Servicios Core (`docker-compose.yml`)

| Servicio | Imagen Pineada (`.env.example`) | Usuario | RootFS | Límites Perfil A Default (`mem` / `cpu` / `pids`) | Healthcheck |
| :--- | :--- | :---: | :---: | :---: | :--- |
| **`bootstrap-init`** | `alpine:3.21` | `root` (caps mínimas `CHOWN`, `FOWNER`, `DAC_OVERRIDE`) | `read_only` | `32m` / `0.25` / `32` | One-shot (`restart: "no"`), condición `service_completed_successfully`. |
| **`proxy`** | `traefik:v3.6.8` | `65534:65534` (`nobody`) | `read_only` + `/tmp` 8m | `64m` (`44MiB` Go) / `0.25` / `64` | `traefik healthcheck --ping` (`start_interval: 5s`, estable `60s`). |
| **`zitadel-api`** | `ghcr.io/zitadel/zitadel:v4.13.0` | `1000:1000` (`ZITADEL_UID:GID`) | `read_only` + `/tmp` 16m | `300m` (`220MiB` Go) / `1.0` / `128` | `/app/zitadel ready` (`start_interval: 5s`, estable `60s`). |
| **`zitadel-login`** | `ghcr.io/zitadel/zitadel-login:v4.13.0` | `1000:1000` (`ZITADEL_UID:GID`) | `read_only` + `/tmp` 16m + `/app/.next/cache` 16m | `160m` (`96MB` V8) / `0.5` / `128` | `NODE_OPTIONS=--max-old-space-size=16 node /app/healthcheck.mjs ...` (`60s`). |
| **`mail-relay`** | `python:3.12.16-alpine` | `1000:1000` (`ZITADEL_UID:GID`) | `read_only` + `/tmp` 8m | `48m` / `0.25` / `32` | `GET http://127.0.0.1:8025/healthz` (`start_interval: 5s`, estable `60s`). |
| **`postgres`** | `postgres:17.2-alpine` | `postgres` (drop de privs en entrypoint) | `read_only` + `/tmp` 16m + `/var/run/postgresql` 16m | `192m` / `1.0` / `128` (`shm_size: 64m`) | `pg_isready -d "$POSTGRES_DB" -U "$POSTGRES_ADMIN_USER"` (cada `15s`). |

**Presupuesto agregado de cómputo por Perfil Conmutable (`./scripts/profile.sh`):**
- **Perfil A (`a` — Default, 5 contenedores):** **`764 MB`** techo `mem_limit` (**`~360–470 MB` RAM real RSS**) y `3.0 vCPU` nominales, conservando 100% de capacidades de Auth, Login V2 y correo HTTPS Brevo.
- **Perfil B (`b` — Lean, 3 contenedores):** **`652 MB`** techo (**`~280–370 MB` RSS**), eliminando `proxy` y `mail-relay` (`docker-compose.profile-b.yml`).
- **Perfil C (`c` — Zero-Moment, 2 contenedores):** **`400 MB`** techo (**`~185–250 MB` RSS**), solo `postgres` + `zitadel-api` con Login V1 integrado (`docker-compose.profile-c.yml`).
- **Perfil Baseline (`baseline` — Full + Observabilidad, 9 contenedores):** **`3,776 MB`** techo (**`~1.05–1.65 GB` RSS**). Ver comparativa visual e infografías en [05-perfiles-memoria-y-optimizacion-recursos.md](./05-perfiles-memoria-y-optimizacion-recursos.md).

### 2.2 Servicios del Overlay de Observabilidad (`docker-compose.observability.yml`)

| Servicio | Perfil Compose | Imagen Pineada | Puerto / Binding | Límites (`mem` / `cpu` / `pids`) |
| :--- | :---: | :--- | :--- | :---: |
| **`prometheus`** | `observability` | `prom/prometheus:v3.2.1` | `127.0.0.1:9090 -> :9090` | `512m` / `0.5` / `128` |
| **`alertmanager`** | `observability` | `prom/alertmanager:v0.28.1` | `127.0.0.1:9093 -> :9093` | `128m` / `0.25` / `64` |
| **`blackbox-exporter`** | `observability` | `prom/blackbox-exporter:v0.25.0` | Interno `:9115` | `64m` / `0.25` / `64` |
| **`postgres-exporter`** | `observability` | `prometheuscommunity/postgres-exporter:v0.16.0` | Interno `:9187` | `128m` / `0.25` / `64` |
| **`otel-collector`** | `tracing` | `otel/opentelemetry-collector-contrib:0.120.0` | Interno `:4317` (gRPC), `:4318` (HTTP) | `256m` / `0.5` / `128` |

### 2.3 Volúmenes Persistentes

| Volumen | Servicio(s) | Punto de Montaje | Propósito y Criticidad |
| :--- | :--- | :--- | :--- |
| **`postgres-data`** | `postgres` (`rw`) | `/var/lib/postgresql/data` | **CRÍTICO.** Contiene todo el EventStore (`eventstore.events2`), proyecciones, organizaciones, proyectos, grants y usuarios. Respaldado diariamente por `scripts/backup.sh`. |
| **`zitadel-bootstrap`** | `bootstrap-init` (`rw`), `zitadel-api` (`rw`), `zitadel-login` (`ro`) | `/zitadel/bootstrap` | **ALTO.** Contiene el token `login-client.pat` (`chmod 640`, `1000:1000`) que autentica a `zitadel-login` contra `zitadel-api`. |
| **`prometheus-data`** | `prometheus` (`rw`) | `/prometheus` | **MEDIO.** TSDB de métricas con retención default de `15d` (`PROMETHEUS_RETENTION`). |

---

## 3. Enrutamiento de Tráfico (Nginx → Traefik → ZITADEL)

### 3.1 Capa 1: Host Nginx (`nginx/auth.ewapp.com.ar.conf.example`)

Nginx actúa como frontera TLS pública en `:80` (ACME HTTP-01 + redirección `301` a HTTPS) y `:443` (HTTP/2 + TLS 1.2/1.3):

| Regla `location` | Acción / Rate Limit | Destino | Justificación |
| :--- | :--- | :--- | :--- |
| `^~ /debug/` | `return 403;` | Bloqueado | Impide exposición externa de `/debug/metrics`, `/debug/ready`, pprof. |
| `= /oauth/v2/token` | `ewapp_auth_token` (`120r/m`, `burst=60 nodelay`, HTTP `429`) | `ewapp_zitadel_traefik` (`127.0.0.1:8080`) | Soporta tráfico BFF/M2M multi-proyecto y NAT corporativos sin falsos `429`. |
| `~ ^/(zitadel\.session\.v2\.SessionService/\|v2/sessions)` | `ewapp_auth_sensitive` (`20r/m`, `burst=20 nodelay`, HTTP `429`) | `ewapp_zitadel_traefik` (`127.0.0.1:8080`) | Mitigación estricta de fuerza bruta y credential stuffing sobre sesiones. |
| `^~ /ui/v2/login` | `ewapp_auth_general` (`30r/s`, `burst=60 nodelay`) | `ewapp_zitadel_traefik` | Permite ráfagas de assets estáticos Next.js y RSC. |
| `/` | `ewapp_auth_general` (`30r/s`, `burst=60 nodelay`) | `ewapp_zitadel_traefik` | OIDC, SAML, Consola, API v2, gRPC-Web. |

**Buffers de proxy dimensionados para tokens OIDC/SAML grandes:** `client_max_body_size 10m`, `proxy_buffer_size 128k`, `proxy_buffers 4 256k`, `large_client_header_buffers 4 32k`, `keepalive 32`.

### 3.2 Capa 2: Traefik v3 Socketless (`traefik/dynamic.yml`)

Traefik escucha únicamente en `127.0.0.1:8080` (entrypoint `web`) y `:8082` interno (entrypoint `metrics`). Evalúa rutas mediante el *file provider* con expansión de plantilla Go `{{ env "ZITADEL_DOMAIN" }}`:

| Router | Prioridad | Regla de Matching | Middlewares | Backend / Protocolo |
| :--- | :---: | :--- | :--- | :--- |
| `zitadel-root-web` | **400** | `Host(...) && Path(\`/\`)` | `zitadel-root-rewrite` (`/ui/v2/login/`), `zitadel-security-headers`, `zitadel-login-ratelimit` | `http://zitadel-login:3000` |
| `zitadel-login-web` | **250** | `Host(...) && PathPrefix(\`/ui/v2/login\`)` | `zitadel-security-headers`, `zitadel-login-ratelimit` | `http://zitadel-login:3000` |
| `zitadel-api-alias-web` | **200** | `Host(...) && PathPrefix(\`/api\`)` | `zitadel-strip-api`, `zitadel-security-headers` | `h2c://zitadel-api:8080` |
| `zitadel-canonical-web` | **100** | `Host(...) && !/ui/v2/login && !/api && !/debug/metrics && !/` | `zitadel-security-headers` | `h2c://zitadel-api:8080` |

> [!NOTE]
> **¿Por qué `h2c://` hacia `zitadel-api:8080`?** ZITADEL expone simultáneamente REST, OIDC, SAML y **gRPC** sobre el mismo puerto `8080`. HTTP/2 Cleartext (`h2c`) permite a Traefik multiplexar tráfico gRPC y HTTP/2 internamente sin terminar TLS doble dentro de la red Docker bridge de host único.

### 3.3 Mecanismo de Arranque Ordenado y Bootstrap PAT (`zitadel-login`)

```mermaid
sequenceDiagram
    participant BI as bootstrap-init (alpine)
    participant PG as postgres:17.2
    participant API as zitadel-api (UID 1000)
    participant LOG as zitadel-login (UID 1000)
    participant PRX as proxy (Traefik)

    BI->>BI: chown 1000:1000 /zitadel/bootstrap<br/>chmod 750 dir, 640 pat
    BI-->>API: Exit 0 (service_completed_successfully)
    PG-->>API: pg_isready OK (service_healthy)
    API->>PG: start-from-init (crea/migra esquemas y rol runtime)
    API->>API: Escribe /zitadel/bootstrap/login-client.pat (rw)
    API-->>LOG: /app/zitadel ready (service_healthy)
    LOG->>LOG: Lee /zitadel/bootstrap/login-client.pat (ro)<br/>Configura CUSTOM_REQUEST_HEADERS (Host, X-Forwarded-Proto)
    LOG-->>PRX: /ui/v2/login/healthy OK (service_healthy)
    PRX->>PRX: Habilita tráfico en 127.0.0.1:8080
```

---

## 4. Diseño de Base de Datos y Tuning PostgreSQL 17

ZITADEL v4 utiliza un patrón **Event Sourcing + CQRS** sobre PostgreSQL:
- Las escrituras transaccionales se anexan en la tabla inmutable `eventstore.events2`.
- Proyecciones asíncronas materializan vistas de lectura optimizadas (usuarios, sesiones, grants, apps) en esquemas `projections.*`.

### Parámetros configurados en `docker-compose.yml`

| Parámetro PostgreSQL | Valor Default | Variable `.env` | Propósito |
| :--- | :---: | :--- | :--- |
| `POSTGRES_INITDB_ARGS` | `--data-checksums` | *(fijo en compose)* | Detecta corrupción silenciosa de páginas en disco (solo aplica en `initdb` inicial). |
| `shared_buffers` | `256MB` | `POSTGRES_SHARED_BUFFERS` | ~25% del límite de memoria del contenedor (`1g`). |
| `effective_cache_size` | `768MB` | `POSTGRES_EFFECTIVE_CACHE_SIZE` | Orienta al planificador de consultas sobre el cache combinado (PG + OS). |
| `work_mem` | `8MB` | `POSTGRES_WORK_MEM` | Memoria por operación de sort/hash; acota picos bajo `max_connections=100`. |
| `maintenance_work_mem` | `64MB` | `POSTGRES_MAINTENANCE_WORK_MEM` | Acelera `VACUUM (ANALYZE)` semanal y creación de índices en migraciones. |
| `max_connections` | `100` | `POSTGRES_MAX_CONNECTIONS` | Alerta Prometheus `PostgresHighConnections` dispara si supera `80%` durante 5m. |
| `log_min_duration_statement` | `500` (ms) | `POSTGRES_LOG_MIN_DURATION_MS` | Registra consultas lentas (>500 ms) para diagnóstico de índices/proyecciones. |
| `log_checkpoints` / `log_lock_waits` | `on` / `on` | *(fijo en compose)* | Visibilidad de presión de I/O y contención de bloqueos. |

---

## 5. Referencia Completa de Variables de Entorno (`.env.example`)

| Categoría | Variables Clave | Descripción / Restricciones |
| :--- | :--- | :--- |
| **Dominio y URL Pública** | `ZITADEL_DOMAIN`, `ZITADEL_PUBLIC_SCHEME`, `ZITADEL_EXTERNALPORT`, `ZITADEL_EXTERNALSECURE`, `ZITADEL_BASE_URL` | Deben ser consistentes (`doctor.sh` valida que `ZITADEL_BASE_URL` contenga `ZITADEL_DOMAIN`). Default: `https://auth.ewapp.com.ar`. |
| **Proxy y Red** | `PROXY_HTTP_BIND_IP` (`127.0.0.1`), `PROXY_HTTP_PUBLISHED_PORT` (`8080`), `TRAEFIK_TRUSTED_IPS`, `TRAEFIK_DASHBOARD_ENABLED` (`false`), `TRAEFIK_LOG_LEVEL`, `TRAEFIK_ACCESSLOG_ENABLED` | `127.0.0.1` impide acceso directo desde Internet saltando Host Nginx. |
| **Criptografía y Bootstrap** | `ZITADEL_MASTERKEY` (**32 chars exactos**), `ZITADEL_MASTERKEY_HOST_FILE`, `LOGIN_CLIENT_PAT_EXPIRATION`, `ZITADEL_UID`, `ZITADEL_GID` | **CRÍTICO:** sin la masterkey original, un dump de PostgreSQL no puede descifrar secretos almacenados en ZITADEL. |
| **Versiones Pineadas** | `ZITADEL_VERSION` (`v4.13.0`), `TRAEFIK_IMAGE` (`traefik:v3.6.8`), `POSTGRES_IMAGE` (`postgres:17.2-alpine`), `ALPINE_IMAGE` (`alpine:3.21`) | Sin tags `:latest` mutables. `update.sh` actualiza `ZITADEL_VERSION` y advierte sobre Traefik. |
| **Base de Datos** | `POSTGRES_HOST`, `POSTGRES_PORT`, `POSTGRES_DB`, `POSTGRES_SSL_MODE`, `POSTGRES_ADMIN_USER`, `POSTGRES_ADMIN_PASSWORD`, `ZITADEL_DB_USER`, `ZITADEL_DB_PASSWORD` | Separación entre rol admin (init/migraciones/backups) y rol runtime (`zitadel`). Fallback automático a admin si `ZITADEL_DB_*` no está definido. |
| **Recursos y Logs Docker** | `*_MEM_LIMIT`, `*_CPUS`, `POSTGRES_SHM_SIZE`, `DOCKER_LOG_MAX_SIZE` (`20m`), `DOCKER_LOG_MAX_FILE` (`5`) | Evita agotamiento de disco por logs de contenedores (`100 MB` máx/servicio). |
| **Observabilidad y OTel** | `ZITADEL_INSTRUMENTATION_METRIC_EXPORTER_TYPE`, `ZITADEL_INSTRUMENTATION_TRACE_EXPORTER_*`, `LOGIN_OTEL_*`, `PROMETHEUS_BIND_IP`, `PROMETHEUS_RETENTION` | El overlay `docker-compose.observability.yml` activa automáticamente `prometheus` en `zitadel-api`. |
| **Correo y Mail Relay** | `MAIL_PROVIDER` (`brevo` \| `brevo-smtp` \| `smtp` \| `log`), `MAIL_SENDER_ADDRESS`, `MAIL_SENDER_NAME`, `MAIL_REPLY_TO`, `MAIL_FORCE_SENDER`, `MAIL_STRICT_CONFIG`, `BREVO_API_KEY`, `BREVO_API_URL`, `BREVO_TAGS`, `BREVO_SANDBOX`, `BREVO_SMTP_*`, `SMTP_*` | ZITADEL entrega siempre a `mail-relay:2525`; cambiar `MAIL_PROVIDER` en `.env` + `docker compose up -d` aplica al instante (incluso en DB existentes). Verificado por `doctor.sh` y `test-mail.sh`. |
| **Backups y Operaciones** | `BACKUP_DIR`, `BACKUP_RETENTION_DAYS` (`7`), `BACKUP_MIN_KEEP` (`5`), `PRE_UPDATE_BACKUP_RETENTION_DAYS` (`30`), `BACKUP_AGE_RECIPIENT`, `BACKUP_AGE_IDENTITY_FILE`, `BACKUP_ENCRYPTION_REQUIRED`, `BACKUP_RCLONE_REMOTE` | Retención diferenciada por tag (`daily`, `manual`, `pre-update`), cifrado asimétrico `age` y copia offsite `rclone`. |
| **Automatización y Alertas** | `OPS_LOG_DIR`, `AUTO_UPDATE_ALLOW_MAJOR` (`false`), `AUTO_ROLLBACK_ON_FAILURE` (`true`), `GITHUB_TOKEN`, `DOCKER_PRUNE_SCOPE` (`project`), `DISK_WARN_PERCENT` (`85`), `TLS_CERT_WARN_DAYS` (`14`), `ALERT_WEBHOOK_URL` | `ALERT_WEBHOOK_URL` emite JSON compatible con Slack (`text`) y Discord (`content`). |

---

## 6. Infraestructura de Identidad como Código (`terraform/`)

El directorio `terraform/` implementa configuración declarativa de ZITADEL mediante el proveedor oficial `zitadel/zitadel (~> 2.0)` (Terraform `>= 1.6.0`), autenticándose vía JWT Profile (`zitadel_jwt_profile_file`, fuera de Git):

| Archivo | Responsabilidad | Recursos Gestionados Actualmente |
| :--- | :--- | :--- |
| `versions.tf` | Pin de versión de Terraform y proveedor `zitadel/zitadel`. | Bloque `terraform` y `provider "zitadel"`. |
| `variables.tf` | Contrato parametrizable para staging/prod. | Dominio, puerto, archivo JWT (`sensitive`), nombres de org/proyecto/app y redirect URIs. |
| `main.tf` | Declaración de identidad base y licenciamiento multi-tenant de eWapp. | `zitadel_org.ewapp`, `zitadel_login_policy.ewapp` (Passkeys + TOTP/U2F + `force_mfa_local_only` + anti-enumeración), políticas de contraseña/lockout, `zitadel_project.ewapp` (`has_project_check=true`, `project_role_check=true`), roles `admin`/`user`, `zitadel_application_oidc.web` y `zitadel_org.licensed` + `zitadel_project_grant.licensed`. |
| `outputs.tf` | Exportación de IDs generados. | `org_id`, `project_id`, `web_oidc_client_id`. |
| `terraform.tfvars.example` | Plantilla de valores por entorno (`terraform.tfvars` y `*.tfstate*` están en `.gitignore`). | Ejemplo para `auth.ewapp.com.ar` y `app.ewapp.com.ar`. |

---

## 7. Registro de Decisiones Arquitectónicas (ADRs)

### ADR-001: Adopción de ZITADEL v4 como Motor IAM/IdP Central
- **Estado:** Aceptado (implementado en `v1.0.0`, actualizado a `v4.13.0`).
- **Contexto:** eWapp requiere un IdP multi-tenant que soporte SSO OIDC/SAML 2.0, licenciamiento B2B (*Project Grants*), auditoría inmutable y bajo consumo de memoria en comparación con stacks JVM pesados (Keycloak).
- **Decisión:** Adoptar ZITADEL v4 (binario Go + EventStore sobre PostgreSQL + Login V2 en Next.js).
- **Consecuencias:** (+) Huella de memoria acotada (~1.5 GB total para API + Login), multi-tenancy nativo con *Project Grants* ideal para terceros licenciados, EventStore auditable, proveedor Terraform oficial. (−) La masterkey de 32 bytes es un activo criptográfico crítico e irrecuperable si se pierde; el esquema EventStore exige disciplina de backups y crecimiento controlado de PostgreSQL.

### ADR-002: Terminación TLS en Host Nginx + Traefik v3 Socketless Interno
- **Estado:** Aceptado (hardened en commit `8bfb355`).
- **Contexto:** Exponer `/var/run/docker.sock` a un proxy que recibe tráfico de Internet representa un riesgo crítico de escalación a root en el host. Además, el host ya gestiona Certbot/TLS en Nginx.
- **Decisión:** Terminar TLS 1.2/1.3 y HSTS en Host Nginx, reenviar por loopback (`127.0.0.1:8080`) a Traefik v3 corriendo como `65534:65534` con `providers.file` (`traefik/dynamic.yml`) sin montar `docker.sock`.
- **Consecuencias:** (+) Elimina por completo el vector de escape por Docker socket; mantiene soporte nativo de `h2c` gRPC y prioridades de rutas ZITADEL. (−) Al existir dos proxies en serie, hay que evitar duplicación de headers de seguridad y mantener sincronizados los límites de tasa (ver hallazgos **AUD-007** y **AUD-008**).

### ADR-003: Separación de Roles PostgreSQL (Admin vs. Runtime)
- **Estado:** Aceptado (implementado en commit `8bfb355`).
- **Contexto:** En `v1.0.0`, ZITADEL ejecutaba todas las consultas runtime usando la cuenta superusuario `postgres`.
- **Decisión:** Separar `POSTGRES_ADMIN_USER` (solo inicialización, migraciones `setup` y `pg_dump`/`pg_restore`) de `ZITADEL_DB_USER` (`zitadel`, mínimo privilegio en tiempo de ejecución), manteniendo fallback retrocompatible si el `.env` legado no define `ZITADEL_DB_USER`.
- **Consecuencias:** (+) Reduce radio de impacto ante SQLi o compromiso del proceso runtime. (−) Exige verificar permisos del rol `zitadel` en restores completos sobre clusters nuevos (ver **AUD-006**).

### ADR-004: Desacople de Login V2 y Compartición Non-Root del Bootstrap PAT
- **Estado:** Aceptado (hardened en commit `8bfb355`).
- **Contexto:** En `v1.0.0`, `zitadel-api` y `zitadel-login` corrían como `user: "0"` (root) únicamente para compartir el archivo `login-client.pat`.
- **Decisión:** Introducir servicio one-shot `bootstrap-init` (`alpine:3.21`) que inicializa la propiedad `1000:1000` (`chmod 750` dir, `640` PAT) antes de arrancar `zitadel-api` (`rw`) y `zitadel-login` (`ro`) como UID/GID `1000:1000`.
- **Consecuencias:** (+) Elimina ejecución como root en ambos contenedores de aplicación. (−) Requiere vigilar la rotación del PAT (ver **AUD-003**).

### ADR-005: Eliminación de Masterkey en Argumentos CLI (`--masterkeyFromEnv` / Docker Secrets)
- **Estado:** Aceptado (implementado en `8bfb355`).
- **Contexto:** Pasar `--masterkey "${ZITADEL_MASTERKEY}"` por CLI exponía la clave en `ps aux`, `/proc/<pid>/cmdline` y `docker inspect`.
- **Decisión:** Usar `--masterkeyFromEnv` por defecto y proveer el overlay `docker-compose.secrets.yml` (`--masterkeyFile /run/secrets/zitadel_masterkey`, archivo `0400`).
- **Consecuencias:** (+) Oculta la masterkey de listas de procesos. Recomendado activar `docker-compose.secrets.yml` en todos los entornos productivos para retirarla también de `docker inspect`.

### ADR-006: Backups Verificados con Cifrado Asimétrico `age` y Metadatos SHA-256
- **Estado:** Aceptado (implementado en `8bfb355`).
- **Contexto:** Los backups de identidad contienen PII y tablas internas sensibles; almacenar una clave simétrica de cifrado en el mismo servidor anula la protección si el host es comprometido.
- **Decisión:** Soportar cifrado asimétrico `age` usando solo la clave pública (`BACKUP_AGE_RECIPIENT`) en el servidor y manteniendo la clave privada offline, acompañado de archivo `.meta` con `sha256`, `dump_sha256` y `zitadel_version`.
- **Consecuencias:** (+) Backups seguros en reposo y offsite (`rclone`). (−) El auto-rollback en `update.sh` no puede descifrar backups `.age` sin la clave privada (requiere estrategia de staging + ventana controlada, ver **AUD-011**).

### ADR-007: Configuración Declarativa de IAM con Terraform
- **Estado:** Aceptado (starter implementado en `8bfb355`).
- **Decisión:** Gestionar organizaciones, políticas, proyectos, roles y apps OIDC en `terraform/` usando el proveedor `zitadel/zitadel`.
- **Consecuencias:** (+) Reproducibilidad entre staging y producción, revisión por PR y trazabilidad Git. (−) Requiere backend remoto cifrado y ampliación a módulos multi-tenant/Project Grants para escalar el ecosistema de terceros licenciados.

### ADR-008: Observabilidad Opt-In mediante Perfiles Compose
- **Estado:** Aceptado (implementado en `8bfb355` y completado en `ef43b15`).
- **Decisión:** Mantener Prometheus (`127.0.0.1:9090`), `postgres-exporter` y `otel-collector` en `docker-compose.observability.yml` con perfiles `observability` y `tracing`, activando `ZITADEL_INSTRUMENTATION_METRIC_EXPORTER_TYPE=prometheus` solo cuando se carga el overlay.
- **Consecuencias:** (+) Cero sobrecarga en despliegues mínimos y aislamiento estricto de `/debug/metrics`. (−) Falta incorporar Alertmanager y visualización (Grafana) para cerrar el ciclo de alertas productivas (ver **AUD-005**).

### ADR-009: Estrategia MFA Multicanal con Deflexión Costo Cero y Enrutamiento WhatsApp-First vía Sidecar HTTP
- **Estado:** Propuesto / Planificado en 4 Etapas ([04-estrategia-mfa-multicanal-whatsapp-sms-totp.md](./04-estrategia-mfa-multicanal-whatsapp-sms-totp.md)).
- **Contexto:** eWapp requiere ofrecer autenticación de doble factor accesible para usuarios finales y organizaciones licenciadas —cubriendo **Google Authenticator**, **App Contraseñas de Apple (iCloud Keychain)**, **Passkeys**, **WhatsApp** y **SMS**— minimizando el OPEX recurrente en Argentina (`+54`) y evitando mantener un fork custom de `zitadel-login`.
- **Decisión:**
  1. Priorizar factores de **costo cero** basados en estándares abiertos ya activos en `terraform/main.tf`: `SECOND_FACTOR_TYPE_OTP` (TOTP RFC 6238 compatible simultáneamente con Google Authenticator y Apple Passwords), Passkeys/WebAuthn (`SECOND_FACTOR_TYPE_U2F` / `PASSWORDLESS_TYPE_ALLOWED`) y `SECOND_FACTOR_TYPE_OTP_EMAIL` vía `mail-relay`.
  2. Resolver WhatsApp y SMS sin forkear `zitadel-login` conectando `zitadel_sms_provider_http` (`SECOND_FACTOR_TYPE_OTP_SMS`) a un sidecar interno endurecido que enruta en primera instancia a **Meta WhatsApp Business Cloud API** directa (plantilla `AUTHENTICATION`, `~USD 0.026`) y conmuta automáticamente a **SMS** (`AWS SNS` o `Brevo SMS`) solo ante error de Meta o reintento dentro de 90 segundos, protegido por lista blanca de prefijos y tope presupuestario diario.
- **Consecuencias:** (+) Ahorro proyectado de 75%–90% frente a SMS puro, cero *vendor lock-in* y compatibilidad intacta con `scripts/update.sh`. (−) Requiere verificación comercial en Meta Business Manager, normalización de numeración móvil argentina (`+549`) y controles anti-*SMS Pumping* en el sidecar.

### ADR-010: Sistema de 4 Perfiles de Memoria Conmutables en Caliente con Perfil A Low-RAM por Defecto
- **Estado:** Aceptado (implementado en [05-perfiles-memoria-y-optimizacion-recursos.md](./05-perfiles-memoria-y-optimizacion-recursos.md) y `scripts/profile.sh`).
- **Contexto:** En servidores single-host o compartidos con otros servicios productivos de eWapp, el techo original de `3,776 MB` (`~1.05–1.65 GB` RSS + picos de `+70–120 MB` cada 10s por subprocesos `node`/`zitadel` en healthchecks) consume memoria innecesaria durante etapas iniciales o de tráfico Tier 1.
- **Decisión:**
  1. Adoptar **Perfil A (`RESOURCE_PROFILE=a`, `764 MB` techo / `~360–470 MB` RSS, 5 contenedores)** como configuración por defecto en `docker-compose.yml` y `.env.example`, acotando `GOMEMLIMIT`/`GOGC` en Go, `--max-old-space-size=96` en V8 (`16` en healthcheck), `shared_buffers=32MB` en PostgreSQL 17, zonas `1m`/`2m` en Host Nginx y `start_interval: 5s` + `interval: 60s` en healthchecks.
  2. Proveer overlays declarativos para **Perfil B (`652 MB`, 3 contenedores)** (`docker-compose.profile-b.yml`), **Perfil C (`400 MB`, 2 contenedores con Login V1 integrado)** (`docker-compose.profile-c.yml`) y **Perfil Baseline (`3,776 MB`, 9 contenedores con observabilidad)** (`docker-compose.observability.yml`), etiquetando cada contenedor con `com.ewapp.resource.profile` y gestionando inspección/conmutación atómica vía `./scripts/profile.sh`.
- **Consecuencias:** (+) Reduce el consumo real de RAM entre **~70% y ~85%** según el perfil elegido; visibilidad instantánea del perfil activo (`./scripts/profile.sh status`) con detección automática de `DRIFT`; todos los scripts operacionales (`maintain.sh`, `smoke-test.sh`, `restore.sh`, `update.sh`, `doctor.sh`) se adaptan dinámicamente al perfil activo. (−) Los Perfiles A/B/C prescinden del stack local Prometheus/Alertmanager hasta que se conmute a `baseline`; los Perfiles B y C requieren aplicar su plantilla correspondiente en Host Nginx (`grpc_pass` directo).
