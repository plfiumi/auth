# Arquitectura de Seguridad, Modelo de Amenazas (STRIDE) y Hardening

> **Clasificación:** Documento Técnico Interno / Apto para Revisión de Clientes Enterprise y Auditores  
> **Alcance:** `auth.ewapp.com.ar` — Stack Docker, Host Nginx, Traefik v3, ZITADEL v4, PostgreSQL 17, Scripts Operativos, Terraform IaC y CI/CD

![Flujos Criptográficos y Defensa en Profundidad](../assets/04-auth-security-flows.jpg)

---

## 1. Modelo de Defensa en Profundidad (6 Capas)

Al operar como **central de autenticación de todos los proyectos propios y licenciados de eWapp**, un compromiso de esta plataforma equivale al compromiso de todo el ecosistema. Por ello la arquitectura aplica controles independientes y redundantes en seis capas:

```mermaid
flowchart TB
    L1["Capa 1: Perímetro y Transporte (Host Nginx)<br/>TLS 1.2/1.3, HSTS Preload, Rate Limits, Bloqueo /debug/ (403)"]
    L2["Capa 2: Enrutamiento Interno (Traefik v3 Socketless)<br/>Bind 127.0.0.1:8080, Sin docker.sock, UID 65534, Bloqueo /debug/metrics (404)"]
    L3["Capa 3: Identidad y Protocolos (ZITADEL v4 + Login V2)<br/>OIDC PKCE S256, RS256 JWKS, Lockout 5 intentos, Password >=12 chars"]
    L4["Capa 4: Aislamiento de Contenedores y Kernel<br/>read_only: true, cap_drop: ALL, no-new-privileges, pids/mem/cpu limits"]
    L5["Capa 5: Datos y Criptografía<br/>Masterkey 32B (env/secret file), PG Role Separation, --data-checksums, age + SHA-256"]
    L6["Capa 6: Gobernanza, IaC y CI/CD<br/>Terraform declarativo, Gitleaks en historial completo, ShellCheck, DR Drill aislado"]

    L1 --> L2 --> L3 --> L4 --> L5 --> L6
```

---

## 2. Matriz de Endurecimiento de Contenedores (Verificada en Código)

Auditoría directa de `docker-compose.yml` y `docker-compose.observability.yml` (commit `ef43b15`):

| Servicio | `user` Non-Root | `read_only` | `no-new-privileges` | `cap_drop: ALL` | `cap_add` | `tmpfs` (`noexec,nosuid`) | Límites (`mem`/`cpu`/`pids`) |
| :--- | :---: | :---: | :---: | :---: | :--- | :---: | :---: |
| **`bootstrap-init`** | No (one-shot) | Sí | Sí | Sí | `CHOWN`, `FOWNER`, `DAC_OVERRIDE` | N/A | `64m` / `0.25` / `32` |
| **`proxy` (Traefik)** | **Sí (`65534:65534`)** | Sí | Sí | Sí | Ninguna | `/tmp` (16m) | `256m` / `0.5` / `128` |
| **`zitadel-api`** | **Sí (`1000:1000`)** | Sí | Sí | Sí | Ninguna | `/tmp` (64m) | `1g` / `1.5` / `256` |
| **`zitadel-login`** | **Sí (`1000:1000`)** | Sí | Sí | Sí | Ninguna | `/tmp` (64m), `.next/cache` (64m) | `512m` / `1.0` / `256` |
| **`postgres`** | Drop a `postgres` | Sí | Sí | Sí | `CHOWN`, `DAC_OVERRIDE`, `FOWNER`, `SETGID`, `SETUID` | `/tmp` (128m), `/var/run/postgresql` (64m) | `1g` / `1.5` / `256` |
| **`prometheus`** | Default (`nobody`) | Sí | Sí | Sí | Ninguna | Vol RW `/prometheus` | `512m` / `0.5` / `128` |
| **`postgres-exporter`** | Default (`nobody`) | Sí | Sí | Sí | Ninguna | Ninguno | `128m` / `0.25` / `64` |
| **`otel-collector`** | Default | Sí | Sí | Sí | Ninguna | Ninguno | `256m` / `0.5` / `128` |

---

## 3. Modelo de Amenazas (STRIDE)

Análisis sistemático de amenazas considerando el rol crítico de **central multi-tenant con aplicaciones de terceros licenciadas**:

| Categoría STRIDE | Amenaza Concreta | Vector de Ataque | Controles Actuales en el Repo | Brechas Residuales (Ref. Auditoría) |
| :--- | :--- | :--- | :--- | :--- |
| **S — Spoofing** | Suplantación de usuarios o administradores IAM | Fuerza bruta, credential stuffing, robo de sesión o contraseñas débiles | Nginx `20r/m` en `/oauth/v2/token` y `/v2/sessions`; Traefik rate limit en Login V2; política `min_length=12` + 4 clases + lockout tras 5 intentos (`terraform/main.tf`). | Falta forzar MFA/Passkey en `zitadel_login_policy` (**AUD-009**); `PASSWORDCHANGEREQUIRED: "false"` en primer admin (**AUD-001**). |
| **S — Spoofing** | Falsificación de cabeceras `X-Forwarded-For` / `Host` | Bypass de rate limiting o envenenamiento de enlaces de reset de contraseña | Nginx fija `Host $host`, `X-Real-IP`, `X-Forwarded-Proto https`; Traefik escucha solo en `127.0.0.1:8080`. | `TRAEFIK_TRUSTED_IPS` incluye redes RFC1918 completas en lugar de restringirse a `127.0.0.1/32` (**AUD-007**). |
| **T — Tampering** | Manipulación de backups o downgrade de versión en DR | Corrupción en tránsito/disco o ataque a almacenamiento offsite | `.meta` con `sha256` + `dump_sha256` + `zitadel_version`; `restore.sh` verifica checksum y versión antes de restaurar; `--data-checksums` en Postgres. | Cifrado `age` es opcional por defecto (`BACKUP_ENCRYPTION_REQUIRED=false`) (**AUD-004**). |
| **T — Tampering** | Escape de contenedor / modificación de binarios en runtime | Compromiso de Traefik o Next.js (`zitadel-login`) | `read_only: true`, `cap_drop: ALL`, `no-new-privileges`, `tmpfs noexec,nosuid`, Traefik **sin `docker.sock`**. | Imágenes pineadas por tag semántico (no por digest `@sha256:...` inmutable). |
| **R — Repudiation** | Negación de acciones administrativas o accesos licenciados | Borrado de logs locales o falta de trazabilidad | EventStore inmutable en PostgreSQL (`eventstore.events2`), `ZITADEL_ACCESS_LOG_STDOUT_ENABLED=true`, `TRAEFIK_ACCESSLOG_ENABLED=true`. | Logs en driver `json-file` local rotan a los `100 MB` sin envío a SIEM/Loki (**AUD-014**). |
| **I — Information Disclosure** | Exposición de `ZITADEL_MASTERKEY`, credenciales DB o métricas internas | Filtración en Git, procesos del host, dumps sin cifrar o scraping de `/debug/metrics` | `--masterkeyFromEnv` + `docker-compose.secrets.yml`; `/debug/` bloqueado en Nginx (`403`) y Traefik (`404`); Prometheus solo en `127.0.0.1:9090`; Gitleaks en CI; `.gitignore` excluye `.env`, `secrets/`, `*.dump*`, `*.tfstate*`. | `BACKUP_ENCRYPTION_REQUIRED=false`; tráfico interno Postgres sin TLS (`POSTGRES_SSL_MODE=disable`) (**AUD-002**). |
| **D — Denial of Service** | Indisponibilidad total del ecosistema eWapp por caída de auth | Flood de requests, agotamiento de conexiones PG, disco lleno o update fallido | Rate limits Nginx + Traefik; límites `mem`/`cpu`/`pids`; `maintain.sh` monitorea disco (`DISK_WARN_PERCENT=85`); `update.sh` con auto-rollback. | Arquitectura SPOF (host único); cortes durante `update.sh`; Alertmanager ausente (**AUD-005**, **AUD-010**). |
| **E — Elevation of Privilege** | Acceso cruzado entre tenants / uso de app licenciada sin licencia | Usuario de Org A intenta acceder a App Licenciada B, o compromiso de `postgres-exporter` / `login-client.pat` | Separación de roles `POSTGRES_ADMIN_USER` vs `ZITADEL_DB_USER`; `zitadel-login` monta `zitadel-bootstrap` en `:ro`. | `has_project_check = false` y `project_role_check = false` en `terraform/main.tf` (**AUD-009**); `postgres-exporter` usa superusuario (**AUD-002**); PAT `login-client` vence en `2099` (**AUD-003**). |

---

## 4. Gestión de Secretos, Criptografía y Política de Rotación

### 4.1 Inventario y Clasificación de Secretos

| Secreto | Ubicación / Modo | Nivel | Efecto si se Compromete | Efecto si se Pierde | Rotación Recomendada |
| :--- | :--- | :---: | :--- | :--- | :--- |
| **`ZITADEL_MASTERKEY`** (exactamente 32 bytes) | `secrets/zitadel_masterkey` (`0400`, recomendado) o `.env` (`0600`) | **CRÍTICO (Tier 0)** | Descifrado de secretos internos en backups de DB (llaves de firma OIDC, secretos IdP, tokens). | **Pérdida irreversible** de descifrado de toda la DB y backups históricos. | Custodia offline en bóveda/HSM/gestor empresarial (split-knowledge); rotación solo con procedimiento oficial ZITADEL. |
| **`POSTGRES_ADMIN_PASSWORD`** | `.env` (`0600`) | **CRÍTICO** | Control total de la base `zitadel` y EventStore. | Recuperable vía acceso root/contenedor local. | Cada 180 días o ante baja de personal con acceso. |
| **`ZITADEL_DB_PASSWORD`** | `.env` (`0600`) | **ALTO** | Lectura/escritura de tablas operativas de ZITADEL. | Recuperable vía admin PG. | Cada 180 días. |
| **`login-client.pat`** | Volumen `zitadel-bootstrap` (`640`, UID `1000`) | **ALTO** | Permite impersonar al cliente `IAM_LOGIN_CLIENT` ante la API de sesiones. | Regenerable desde Consola ZITADEL / reinicio bootstrap. | **Anual** (acortar expiración default `2099-01-01`). |
| **Clave Privada `age`** (`backup-key.txt`) | **OFFLINE** (fuera del servidor de producción) | **CRÍTICO** | Descifrado de backups offsite `.dump.age`. | Imposibilidad de restaurar backups cifrados. | Rotar clave `age` anualmente (con custodia de claves históricas según retención). |
| **Terraform SA JSON Key** (`zitadel-terraform-sa.json`) | `secrets/` (`0600`, fuera de Git) o CI Secret Vault | **CRÍTICO** | Modificación completa de organizaciones, proyectos, roles y apps OIDC. | Regenerable desde Consola ZITADEL (`IAM_OWNER`). | Cada 90 días (múltiples llaves superpuestas en ZITADEL). |
| **`SMTP_PASSWORD`** / **`GITHUB_TOKEN`** / **`ALERT_WEBHOOK_URL`** | `.env` (`0600`) | **MEDIO** | Envío de emails phishing bajo `auth@ewapp.com.ar` o spam de alertas. | Reemitible en proveedor. | Cada 180 días. |

### 4.2 Activación Obligatoria del Overlay de Secretos en Producción

En producción se recomienda **no almacenar `ZITADEL_MASTERKEY` como variable de entorno** en `docker inspect`, sino montarla mediante `docker-compose.secrets.yml`:

```bash
mkdir -p secrets && chmod 700 secrets
printf '%s' "$(openssl rand -hex 16)" > secrets/zitadel_masterkey
chmod 400 secrets/zitadel_masterkey

# Configurar en .env:
#   COMPOSE_FILE=docker-compose.yml:docker-compose.secrets.yml
#   ZITADEL_MASTERKEY_HOST_FILE=./secrets/zitadel_masterkey
#   (y guardar copia cifrada offline en el gestor de secretos corporativo de eWapp)
```

> [!CAUTION]
> **Regla de Oro de la Masterkey:** antes de ejecutar `docker compose up -d` por primera vez, almacena una copia verificada de `ZITADEL_MASTERKEY` en al menos dos custodias offline independientes (p. ej., bóveda corporativa + sobre sellado/KMS). Verificar con `./scripts/doctor.sh` que la longitud sea exactamente 32 caracteres.

---

## 5. Controles de Seguridad en CI/CD (`.github/workflows/ci.yml`)

Cada `push` o `pull_request` hacia `main` ejecuta automáticamente dos jobs con permiso mínimo (`contents: read`):

1. **`lint-and-validate`:**
   - Verificación sintáctica `bash -n` sobre todos los `scripts/*.sh`.
   - Análisis estático `shellcheck -x -S warning scripts/*.sh`.
   - Validación de manifiestos Compose para los 3 modos: base, overlay `secrets`, y overlay `observability` + `tracing`.
   - Validación de sintaxis YAML en `traefik/dynamic.yml` y `observability/*.yml`.
   - Prueba `dry-run` del instalador `install-automation.sh` en ambos modos (`systemd` y `cron` con `--with-dr-drill`).
   - Guarda anti-typo de dominio en `.env.example` (`! grep -E '\.com\.a([^r]|$)'`).
2. **`secret-scan`:**
   - Checkout con historial completo (`fetch-depth: 0`) y escaneo con `gitleaks/gitleaks-action@v2`.

*Mejoras priorizadas en la Auditoría (**AUD-015**): incorporar `terraform fmt -check`, `terraform validate`, `promtool check config/rules`, escaneo Trivy de imágenes pineadas y pineo por SHA de acciones de GitHub.*

---

## 6. Matriz de Cumplimiento y Estándares

| Estándar / Marco | Controles Clave Aplicables | Estado Actual eWapp Auth | Acciones para Cumplimiento Pleno |
| :--- | :--- | :---: | :--- |
| **OAuth 2.1 / RFC 9700 (Security BCP)** | PKCE obligatorio (`S256`), exact redirect URI match, JWT `RS256`, no Implicit/ROPC, rotación de tokens. | **Alto (85%)** | Exigir `has_project_check` + `project_role_check`, estandarizar Access Token TTL ≤ 15 min. |
| **OWASP ASVS v4.0 / v5.0 (V2/V3/V4)** | Política de contraseñas >=12 chars, anti-brute-force, sesiones seguras, MFA para admins. | **Medio-Alto (75%)** | Agregar `zitadel_login_policy` (MFA/Passkey obligatorio para admins) y CSP afinada sin headers duplicados. |
| **NIST SP 800-63B (AAL2)** | Autenticadores resistentes a phishing (WebAuthn/Passkeys), bloqueo tras intentos fallidos, TLS 1.2+. | **Medio-Alto (75%)** | Habilitar Passkeys/WebAuthn por defecto en Login V2 y forzar AAL2 en roles privilegiados. |
| **CIS Docker Benchmark** | Non-root, `read_only`, `cap_drop: ALL`, sin `docker.sock`, límites de recursos y logs acotados. | **Muy Alto (90%)** | Pinear digests SHA-256 de imágenes, eliminar `cap_add` residual de Postgres cuando sea viable o migrar a managed DB. |
| **Ley 25.326 (Argentina) / GDPR** | Confidencialidad de datos personales, backups cifrados, control de acceso y trazabilidad de accesos. | **Medio (65%)** | Hacer obligatorio cifrado `age` en backups, definir retención/anonimización y centralizar logs de auditoría. |
| **SOC 2 Type II / ISO 27001** | Gestión de cambios (IaC + PR), DR probado mensualmente, alertas activas, retención de auditoría >= 1 año. | **Medio (60%)** | Conectar Alertmanager, exportar logs a SIEM inmutable, separar Staging/Prod y usar backend remoto de Terraform. |
