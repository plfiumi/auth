# Perfiles de Memoria, Optimización de Recursos y Conmutación en Caliente

> **Sistema:** eWapp Identity Platform (`auth.ewapp.com.ar`)  
> **Perfil por defecto:** **Perfil A — Tuned Core** (`RESOURCE_PROFILE=a`, `764 MB` techo nominal / `~360–470 MB` RAM real RSS, 5 contenedores)  
> **CLI de inspección y cambio en producción:** `./scripts/profile.sh` (`status` | `list` | `switch <a|b|c|baseline>`)  
> **Decisión arquitectónica:** `ADR-010` ([01-arquitectura-tecnica.md](./01-arquitectura-tecnica.md))

---

## 1. Propósito y Resumen Ejecutivo

En despliegues single-host o servidores compartidos con otras cargas productivas del ecosistema eWapp, la huella de memoria original del stack completo con observabilidad (**`3,776 MB`** de techo `mem_limit` y **`~1.05 – 1.65 GB`** de consumo real RSS más picos periódicos de `+70–120 MB` cada 10s por subprocesos de healthcheck) resulta sobredimensionada para etapas de arranque (*Zero-Moment*) o tráfico moderado (Tier 1).

Para permitir que la plataforma opere con **el menor consumo de memoria posible** sin perder la capacidad de escalar nuevamente con un solo comando, el repositorio implementa **4 perfiles de recursos conmutables en producción** mediante `./scripts/profile.sh`:

1. **`a` (`Tuned Core` — DEFAULT):** **5 contenedores**, **`764 MB`** límite (`-80%`), **`~360–470 MB` RSS**. Conserva **100% de las capacidades de autenticación, consola, UI Next.js Login V2, Traefik y `mail-relay` HTTPS a Brevo**, eliminando únicamente el stack local de Prometheus/Alertmanager y acotando heaps Go/V8, pools PostgreSQL y frecuencia de healthchecks.
2. **`b` (`Lean Stack`):** **3 contenedores**, **`652 MB`** límite (`-83%`), **`~280–370 MB` RSS**. Mantiene Login V2 moderno, pero elimina los sidecars `proxy` (Traefik) y `mail-relay`, enrutando tráfico directamente desde Host Nginx (`grpc_pass` sobre `h2c`).
3. **`c` (`Zero-Moment Ultra-Minimal`):** **2 contenedores únicamente (`postgres` + `zitadel-api`)**, **`400 MB`** límite (`-89%`), **`~185–250 MB` RSS**. Máximo ahorro físico posible: apaga también `zitadel-login` (Next.js/Node.js) y `bootstrap-init`, utilizando la interfaz **Login V1 integrada** en el binario Go de ZITADEL v4 (`/ui/login`).
4. **`baseline` (`Full Enterprise + Observability`):** **9 contenedores**, **`3,776 MB`** límite (`100%`), **`~1.05–1.65 GB` RSS**. Topología original de máxima holgura (`1g` PostgreSQL con `256MB` `shared_buffers` y `100` conexiones, `1g` `zitadel-api`, `512m` `zitadel-login`) más el stack completo de Prometheus, Alertmanager, `postgres-exporter` y `blackbox-exporter`.

---

## 2. Matriz Comparativa Integral (4 Perfiles)

| Dimensión / Capacidad | 1. Perfil A *(Default)* | 2. Perfil B *(Lean)* | 3. Perfil C *(Zero-Moment)* | 4. Perfil Baseline *(Full)* |
| :--- | :---: | :---: | :---: | :---: |
| **Identificador (`RESOURCE_PROFILE`)** | **`a`** | **`b`** | **`c`** | **`baseline`** |
| **Contenedores Permanentes Activos** | **5** (`-4`) | **3** (`-6`) | **2** (`-7`) | **9** |
| **Techo Total `mem_limit` (`docker-compose`)** | **`764 MB`** (`-80%`) | **`652 MB`** (`-83%`) | **`400 MB`** (`-89%`) | `3,776 MB` (`100%`) |
| **Consumo Real Estimado (RSS estable)** | **`~360 – 470 MB`** | **`~280 – 370 MB`** | **`~185 – 250 MB`** | `~1,050 – 1,650 MB` |
| **Archivos Compose (`COMPOSE_FILE`)** | `docker-compose.yml` | `+ docker-compose.profile-b.yml` | `+ docker-compose.profile-c.yml` | `+ docker-compose.observability.yml` |
| **Interfaz de Login** | **Next.js Login V2** (`/ui/v2/login`) | **Next.js Login V2** (`/ui/v2/login`) | **Login V1 Integrado** (`/ui/login`) | **Next.js Login V2** (`/ui/v2/login`) |
| **SSO OIDC / PKCE / SAML / TOTP / Passkeys** | Completo | Completo | Completo | Completo |
| **Consola Admin (`/ui/console`) & APIs gRPC** | Completo | Completo | Completo | Completo |
| **Enrutamiento Perimetral** | Host Nginx → Traefik → ZITADEL | Host Nginx (`grpc_pass`) → ZITADEL | Host Nginx (`100% grpc_pass`) → API | Host Nginx → Traefik → ZITADEL |
| **Plantilla Host Nginx Requerida** | `auth.ewapp.com.ar.conf.example` | `...profile-b.conf.example` | `...profile-c.conf.example` | `auth.ewapp.com.ar.conf.example` |
| **Correo Transaccional** | `mail-relay` (Brevo HTTPS `:443`) | SMTP directo `:587` *o* Desactivado | Desactivado *(o SMTP directo)* | `mail-relay` (Brevo HTTPS `:443`) |
| **Prometheus + Alertmanager + Exporters** | Desactivado | Desactivado | Desactivado | **Activo** (`15d` TSDB, scrape `15s`) |
| **PostgreSQL (`mem_limit` / `shared_buffers` / `conns`)** | `192m` / `32MB` / `25` | `192m` / `32MB` / `25` | `144m` / `24MB` / `15` | `1g` / `256MB` / `100` |
| **`zitadel-api` (`mem_limit` / `GOMEMLIMIT` / `GOGC` / pool)** | `300m` / `220MiB` / `50` / `8:2` | `300m` / `220MiB` / `50` / `8:2` | `256m` / `190MiB` / `40` / `5:1` | `1g` / `850MiB` / `100` / `25:10` |
| **`zitadel-login` (`mem_limit` / V8 `--max-old-space-size`)** | `160m` / `96 MB` (`16 MB` probe) | `160m` / `96 MB` (`16 MB` probe) | *Contenedor apagado* | `512m` / `384 MB` |
| **`proxy` Traefik (`mem_limit` / `GOMEMLIMIT`)** | `64m` / `44MiB` (sin `:8082`) | *Contenedor apagado* | *Contenedor apagado* | `256m` / `200MiB` (`:8082` activo) |
| **`mail-relay` (`mem_limit` / `PYTHONOPTIMIZE`)** | `48m` / `2` | *Contenedor apagado* | *Contenedor apagado* | `128m` / `2` |
| **Healthchecks en Estado Estable** | `60s` (`start_interval: 5s`) | `60s` (`start_interval: 5s`) | `60s` (`start_interval: 5s`) | `15s` |
| **Zonas Shared Memory en Host Nginx** | `5 MB` (`3x1m` req + `2m` SSL) | `5 MB` (`3x1m` req + `2m` SSL) | `5 MB` (`3x1m` req + `2m` SSL) | `5 MB` *(antes `40 MB`)* |
| **Tope Contenedor Simulacro DR (`test-restore.sh`)** | `96m` (`16MB` `shared_buffers`) | `96m` (`16MB` `shared_buffers`) | `96m` *(o desactivar timer DR)* | `96m` |

---

## 3. Infografías Detalladas: Ganancias vs. Sacrificios por Perfil

### 3.1 Infografía 1/4 — Perfil A: Tuned Core (Default Recomendado)

![1/4 — Profile A: Tuned Core (Balanced Low-RAM)](../assets/07-memory-profile-a-tuned-core.jpg)

- **Topología activa (5 contenedores):** `postgres` (`192m`) + `zitadel-api` (`300m`) + `zitadel-login` (`160m`) + `proxy` (`64m`) + `mail-relay` (`48m`).
- **Ganancias (`WINS`):**
  - **Ahorro inmediato de `~700 – 1,150 MB` de RAM real (`~70%` menos RSS y `-80%` en `mem_limit`)** respecto del stack Baseline con observabilidad.
  - **Cero pérdida funcional de cara al usuario o aplicaciones integradas:** se conservan Login V2 en Next.js, Consola Admin, enrutamiento socketless Traefik y envío de correos transaccionales por HTTPS `:443` hacia Brevo REST API v3.
  - **Eliminación de picos de `+70–120 MB` cada 10s:** los healthchecks usan `start_interval: 5s` para arrancar rápido (~20s) pero pasan a `60s` en régimen estable, y el probe de `zitadel-login` limita su proceso auxiliar de Node.js a `NODE_OPTIONS=--max-old-space-size=16`.
  - **Control del Page Cache en cgroups Linux:** bajar `POSTGRES_MEM_LIMIT` de `1g` a `192m` impide que `pg_dump` o `VACUUM` acumulen ~600 MB de page cache dentro del cgroup de PostgreSQL desplazando memoria de otros servicios del host.
- **Sacrificios (`LOSSES`):**
  - Sin historial local TSDB de Prometheus (`127.0.0.1:9090`) ni evaluación continua de reglas de Alertmanager (los chequeos `doctor.sh`, `smoke-test.sh` y alertas webhook de `systemd` `OnFailure` permanecen activos).
  - Detección de caída de contenedor en régimen estable hasta en `60s` (en lugar de `10s–15s`).
  - Menor techo de concurrencia simultánea de base de datos (`max_connections=25`, pool `8/2`), suficiente para tráfico Tier 1 (<25k MAU, 5–30 RPS de tokens).

---

### 3.2 Infografía 2/4 — Perfil B: Lean 3-Container Stack

![2/4 — Profile B: Lean 3-Container Stack](../assets/08-memory-profile-b-lean-stack.jpg)

- **Topología activa (3 contenedores):** `postgres` (`192m`) + `zitadel-api` (`300m`) + `zitadel-login` (`160m`). Se apagan y remueven `proxy` (Traefik), `mail-relay` y los 4 contenedores de observabilidad.
- **Ganancias (`WINS`):**
  - **Ahorro de `~800 – 1,250 MB` de RAM real (`~76%` menos RSS, techo `652 MB`)**, eliminando 6 contenedores y 6 procesos `containerd-shim` del host (~60 MB adicionales en espacio de usuario del host).
  - **Mantiene la experiencia moderna de Login V2 (`zitadel-login`)** y la Consola de Administración completa.
  - **Menor latencia de red interna:** elimina el doble salto de reverse proxy (`Nginx → Traefik → ZITADEL`), pasando directamente de Host Nginx a `zitadel-login` (`HTTP :3000`) y `zitadel-api` (`grpc_pass` sobre `h2c`).
- **Sacrificios (`LOSSES`):**
  - **Eliminación de `mail-relay`:** se pierde el transporte por Brevo REST API HTTPS (`:443`) y el cambio en caliente de proveedor vía `MAIL_PROVIDER` en `.env`. Opciones: dejar el correo desactivado en etapa inicial o apuntar ZITADEL por SMTP directo (`DIRECT_SMTP_HOST=smtp-relay.brevo.com:587` + `configure-zitadel-mail.sh`).
  - **Acoplamiento de rutas en Host Nginx:** requiere instalar la plantilla [nginx/auth.ewapp.com.ar.profile-b.conf.example](../../nginx/auth.ewapp.com.ar.profile-b.conf.example) en `/etc/nginx/sites-available/`.
  - Sin métricas locales Prometheus/Alertmanager.

---

### 3.3 Infografía 3/4 — Perfil C: "Zero-Moment" Ultra-Minimal (2 Contenedores)

![3/4 — Profile C: "Zero-Moment" Ultra-Minimal](../assets/09-memory-profile-c-zero-moment.jpg)

- **Topología activa (2 contenedores en total):** únicamente **`postgres` (`144m`, `24MB` `shared_buffers`)** + **`zitadel-api` (`256m`, `GOMEMLIMIT=190MiB`, `GOGC=40`)**. Se apagan 7 contenedores (`zitadel-login`, `bootstrap-init`, `proxy`, `mail-relay` y los 4 de observabilidad).
- **Ganancias (`WINS`):**
  - **Mínimo consumo físico posible para ZITADEL v4 + PostgreSQL 17:** **`~185 – 250 MB` de RAM real RSS** y **`400 MB` de techo total** (`-89%` frente a `3,776 MB`).
  - **Cero runtimes Node.js/V8 ni Python en memoria:** solo un binario Go (`zitadel-api`) y PostgreSQL Alpine.
  - **Funcionalidad IAM Core intacta:** OIDC Authorization Code + PKCE, Refresh Tokens, JWKS (`/oauth/v2/keys`), Client Credentials M2M, SAML 2.0, TOTP (Google Authenticator / Apple Passwords), Passkeys/WebAuthn, Consola Admin (`/ui/console`) y *Project Grants* multi-tenant siguen funcionando.
  - **Proxy 1-a-1:** `100%` del tráfico pasa de Host Nginx a `zitadel-api` vía `grpc_pass` (`h2c`), incluyendo un alias automático `= /ui/v2/login/healthy` → `/debug/ready` en [nginx/auth.ewapp.com.ar.profile-c.conf.example](../../nginx/auth.ewapp.com.ar.profile-c.conf.example) para que los monitores externos sigan recibiendo HTTP `200`.
- **Sacrificios (`LOSSES`):**
  - **Interfaz clásica Login V1 (`/ui/login` renderizada por Go) en lugar de Next.js Login V2:** estética anterior y marcada como *deprecated* en ZITADEL v4 (prevista para retiro en ZITADEL v5+, momento en el cual basta volver al Perfil A o B). No soporta flujos UI custom exclusivos de Session API v2.
  - **Sin envío de correos transaccionales por defecto:** los usuarios no pueden autogestionar *"Olvidé mi contraseña"*, verificación de email ni OTP por correo mientras el correo esté apagado (los administradores siguen pudiendo crear usuarios, asignar contraseñas/MFA y operar OIDC/TOTP/Passkeys).

---

### 3.4 Infografía 4/4 — Estado Baseline Original (9 Contenedores)

![4/4 — Current Status: Baseline Production Stack](../assets/10-memory-profile-baseline-status.jpg)

- **Topología activa (9 contenedores):** `postgres` (`1g`, `256MB` `shared_buffers`, `100` conexiones) + `zitadel-api` (`1g`, pool `25/10`) + `zitadel-login` (`512m`) + `proxy` (`256m`, `:8082/metrics` activo) + `mail-relay` (`128m`) + `prometheus` (`512m`) + `alertmanager` (`128m`) + `postgres-exporter` (`128m`) + `blackbox-exporter` (`64m`).
- **Cuándo activarlo (`./scripts/profile.sh switch baseline`):**
  - Cuando el servidor disponga de **≥ 4–8 GB de RAM dedicada** para Identidad, se haya configurado un receptor real en `observability/alertmanager.yml` (Slack/Discord/PagerDuty/ntfy) o un dashboard Grafana conectado a `127.0.0.1:9090`, y el volumen de organizaciones/aplicaciones demande alta concurrencia sostenida (>30 RPS en `/oauth/v2/token`) y métricas históricas de 15 días.

---

## 4. Runbook Operativo (`RB-13`): Inspección y Conmutación de Perfiles en Producción

### 4.1 Cómo Ver Qué Perfil Está Corriendo Actualmente

Todos los contenedores activos llevan estampada la etiqueta Docker `com.ewapp.resource.profile` y `scripts/profile.sh` cruza automáticamente la configuración de `.env` contra la topología real en ejecución (incluso detectando contenedores legados previos a la etiqueta):

```bash
# 1. Vista completa de operador (perfil en .env vs perfil corriendo en Docker + RAM real por contenedor)
./scripts/profile.sh

# 2. Resumen compacto de una sola línea (ideal para SSH rápido o prompts)
./scripts/profile.sh --short

# 3. Salida JSON estructurada (ideal para scripts de monitoreo externo o CI)
./scripts/profile.sh --json

# 4. Catálogo comparativo rápido en terminal de los 4 perfiles
./scripts/profile.sh list

# 5. Verificación directa por etiquetas Docker o diagnóstico general
docker ps --filter "label=com.docker.compose.project=zitadel" \
  --format 'table {{.Names}}\t{{.Status}}\t{{.Label "com.ewapp.resource.profile"}}'
./scripts/doctor.sh
```

> [!TIP]
> **Detección automática de desfase (`DRIFT`):** si `.env` tiene configurado `RESOURCE_PROFILE=a` pero en Docker siguen corriendo los 9 contenedores del stack anterior (`baseline`), `./scripts/profile.sh` mostrará `Sync State: DRIFT` junto con el comando exacto para reconciliar el servidor.

---

### 4.2 Cómo Cambiar Entre Perfiles en Producción

#### Caso 1: Pasar de `baseline` ↔ `a` (Mismo Host Nginx con Traefik — Cero Cambio en Nginx)

Tanto `a` como `baseline` exponen Traefik en `127.0.0.1:${PROXY_HTTP_PUBLISHED_PORT}` (p. ej. `8080` o `8090`), por lo que **no requieren cambiar el enrutamiento upstream de Host Nginx** (aunque se recomienda aplicar las zonas `1m`/`2m` de [nginx/auth.ewapp.com.ar.conf.example](../../nginx/auth.ewapp.com.ar.conf.example) para ahorrar `35 MB` adicionales en el proceso Nginx del host):

```bash
# Previsualizar todos los cambios sin tocar .env ni contenedores
./scripts/profile.sh switch a --dry-run

# Aplicar Perfil A en caliente (apaga y remueve Prometheus/Alertmanager/Exporters y ajusta límites)
sudo ./scripts/profile.sh switch a --yes

# (Para volver en cualquier momento al stack completo con observabilidad)
sudo ./scripts/profile.sh switch baseline --yes
```

#### Caso 2: Pasar a Perfil `b` (Sin Traefik ni `mail-relay`, Conservando Login V2)

En el Perfil `b`, `zitadel-api` toma directamente el puerto loopback `${PROXY_HTTP_PUBLISHED_PORT}` (p. ej. `8080` u `8090`) sobre `h2c` y `zitadel-login` publica `127.0.0.1:${LOGIN_HTTP_PUBLISHED_PORT:-3000}`:

```bash
# 1. Previsualizar transición
./scripts/profile.sh switch b --dry-run

# 2. Actualizar vhost de Host Nginx a la plantilla directa de Perfil B
#    (ajustar puerto 8080 -> 8090 en upstream ewapp_zitadel_api_h2c si PROXY_HTTP_PUBLISHED_PORT=8090)
sudo cp nginx/auth.ewapp.com.ar.profile-b.conf.example /etc/nginx/sites-available/auth.ewapp.com.ar.conf
sudo nginx -t

# 3. Conmutar contenedores a Perfil B y recargar Nginx
sudo ./scripts/profile.sh switch b --yes
sudo systemctl reload nginx
./scripts/smoke-test.sh
```

#### Caso 3: Pasar a Perfil `c` (*Zero-Moment* Ultra-Minimal — Solo `postgres` + `zitadel-api` con Login V1)

En una base de datos **ya inicializada**, ZITADEL almacena la preferencia `loginV2.required` en el EventStore de la instancia. Al pasar a `c` (o al regresar de `c` hacia `a`/`b`/`baseline`), puedes pasar un PAT de `IAM_OWNER` con `--token-file` (o variable `ZITADEL_PAT`) para que `profile.sh` actualice `/v2/features/instance` automáticamente:

```bash
# 1. Previsualizar transición a Perfil C (400 MB techo total, 2 contenedores)
./scripts/profile.sh switch c --dry-run

# 2. Actualizar vhost de Host Nginx a la plantilla 100% grpc_pass de Perfil C
#    (incluye alias /ui/v2/login/healthy -> /debug/ready para no romper chequeos externos)
#    (ajustar puerto 8080 -> 8090 si PROXY_HTTP_PUBLISHED_PORT=8090)
sudo cp nginx/auth.ewapp.com.ar.profile-c.conf.example /etc/nginx/sites-available/auth.ewapp.com.ar.conf
sudo nginx -t

# 3. Conmutar a Perfil C (desactivando Login V2 automáticamente si se provee PAT, o desde Consola en /ui/console/instance?id=features)
sudo ./scripts/profile.sh switch c --yes --token-file secrets/iam-owner.pat
sudo systemctl reload nginx
./scripts/smoke-test.sh
```

Para **volver de Perfil `c` al Perfil `a` por defecto**:

```bash
sudo cp nginx/auth.ewapp.com.ar.conf.example /etc/nginx/sites-available/auth.ewapp.com.ar.conf
sudo nginx -t
sudo ./scripts/profile.sh switch a --yes --token-file secrets/iam-owner.pat
sudo systemctl reload nginx
./scripts/smoke-test.sh
```
