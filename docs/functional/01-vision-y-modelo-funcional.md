# Documento Funcional Maestro: Visión, Dominio Multi-Tenant y Modelo de Licenciamiento

> **Sistema:** eWapp Identity Platform (`auth.ewapp.com.ar`)  
> **Motor IAM:** ZITADEL v4 (`v4.13.0`) + Login V2 desacoplado  
> **Audiencia:** Dirección Técnica (CTO), Producto, Comercial/Licenciamiento, Arquitectura Empresarial, Equipos de Desarrollo 1st-Party y Partners 3rd-Party  
> **Estado del documento:** Vigente — Baseline alineado al commit `ef43b15` (diciembre 2026)

![eWapp Identity Platform — Central de Autenticación](../assets/01-hero-platform-overview.jpg)

---

## 1. Propósito Estratégico y Visión

La **eWapp Identity Platform** constituye la **Central de Autenticación, Autorización y Gobierno de Identidades (IdP / IAM)** para todo el ecosistema digital de **eWapp**. Su mandato abarca dos grandes universos de productos y servicios bajo un único plano de control auditable:

1. **Aplicaciones propias de eWapp (First-Party / 1P):** plataformas web, aplicaciones móviles nativas, microservicios/APIs backend, portales de clientes y herramientas internas de backoffice desarrolladas por eWapp.
2. **Aplicaciones de terceros licenciadas por eWapp (Third-Party / 3P & ISV):** software desarrollado por terceros o soluciones white-label/co-brandeados que operan bajo licencia comercial de eWapp y delegan en `auth.ewapp.com.ar` el inicio de sesión único (SSO), la verificación de vigencia de licencia, la asignación de roles y el aislamiento por organización cliente.

### 1.1 Objetivos de Negocio

| Objetivo | Descripción | Valor para eWapp |
| :--- | :--- | :--- |
| **Identidad Única (SSO)** | Un mismo usuario accede a múltiples productos eWapp y apps licenciadas sin duplicar credenciales. | Reduce fricción de onboarding, tickets de soporte y superficie de ataque por contraseñas reutilizadas. |
| **Gobierno Centralizado de Licencias** | Las aplicaciones propias y de terceros dependen de *Project Grants* y *Roles* emitidos por eWapp para habilitar acceso. | Permite activar, modificar tier o suspender licencias en tiempo real desde un punto único (*Kill Switch*). |
| **Aislamiento Multi-Tenant B2B** | Cada empresa cliente o partner licenciado puede operar en su propia **Organización** con políticas de seguridad, dominio y marca independientes. | Cumple requisitos de clientes enterprise sin multiplicar despliegues de bases de datos ni instancias. |
| **Federación Enterprise (BYO-IdP)** | Soporte nativo para delegar autenticación a Google Workspace, Microsoft Entra ID (Azure AD), Okta o cualquier IdP SAML 2.0 / OIDC corporativo del cliente. | Desbloquea ventas B2B enterprise donde el cliente exige usar su directorio corporativo. |
| **Trazabilidad e Inmutabilidad (Event Sourcing)** | ZITADEL persiste cada mutación de identidad, permiso, grant y sesión como eventos inmutables en PostgreSQL (`eventstore.events2`). | Provee pista de auditoría verificable para cumplimiento normativo y resolución de disputas comerciales. |
| **Desacople Tecnológico** | Basado en estándares abiertos (OIDC 1.0 / OAuth 2.1, SAML 2.0, gRPC/REST API v2). | Evita vendor lock-in y simplifica la integración de stacks heterogéneos (Node.js, Python, .NET, Java, Go, Flutter, React Native). |

---

## 2. Alcance del Ecosistema

```mermaid
flowchart LR
    subgraph P1["Ecosistema Propio eWapp (1st-Party)"]
        W1["eWapp Web / Portales<br/>(OIDC PKCE)"]
        M1["Apps Móviles iOS/Android<br/>(AppAuth + PKCE)"]
        A1["APIs y Microservicios<br/>(JWT Validation / M2M)"]
        B1["Backoffice Operativo<br/>(SSO + MFA Obligatorio)"]
    end

    subgraph HUB["Central de Autenticación eWapp (auth.ewapp.com.ar)"]
        IDP["ZITADEL v4 IdP<br/>OIDC / SAML 2.0 / gRPC"]
        LOGIN["Login V2 UI<br/>Passkeys / TOTP / Email"]
        GOV["Motor Multi-Tenant<br/>Orgs + Projects + Grants"]
    end

    subgraph P3["Ecosistema de Terceros Licenciados (3rd-Party)"]
        ISV["Apps de Terceros Licenciadas<br/>(Project Grants + Claims)"]
        ENT["Clientes Enterprise B2B<br/>(Org Dedicada + BYO-IdP)"]
        PRT["Partners / Integradores<br/>(Service Users / Private Key JWT)"]
    end

    W1 <--> HUB
    M1 <--> HUB
    A1 <--> HUB
    B1 <--> HUB
    HUB <--> ISV
    HUB <--> ENT
    HUB <--> PRT
```

### 2.1 Qué SI resuelve la Central de Autenticación

- Autenticación de usuarios humanos (contraseña con política robusta, verificación de correo vía SMTP, MFA TOTP/U2F, Passkeys/WebAuthn y federación de IdPs externos).
- Autenticación máquina-a-máquina (M2M) mediante *Service Users* con *Private Key JWT* (preferido) o *PAT* (Personal Access Token) en casos justificados.
- Emisión, firma (RS256/JWKS), introspección y revocación de tokens OIDC/OAuth 2.1 y aserciones SAML 2.0.
- Modelado multi-tenant jerárquico (Instancia → Organizaciones → Proyectos → *Project Grants* → Roles → *User Grants*).
- Control de acceso grueso (*coarse-grained RBAC*) y habilitación de licencias por organización y proyecto.
- Políticas centralizadas o por organización de complejidad de contraseñas, bloqueo por intentos fallidos (*lockout*), expiración de sesiones y branding del portal de login.

### 2.2 Qué NO resuelve la Central de Autenticación (Frontera de Responsabilidad)

- **Autorización fina de negocio (Fine-Grained ABAC / ReBAC):** reglas específicas de dominio (por ejemplo, "el usuario X puede aprobar facturas de hasta USD 5.000 de la sucursal Sur") residen en la aplicación consumidora o en un motor dedicado, consumiendo el `sub`, `org_id` y roles base del JWT.
- **Facturación, cobros y ERP comercial:** la emisión de facturas o pasarelas de pago viven en el sistema comercial de eWapp, el cual impacta la central de autenticación (vía Terraform o API de ZITADEL) para conceder, modificar o revocar *Project Grants*.
- **Almacenamiento de datos transaccionales de negocio:** `auth.ewapp.com.ar` almacena únicamente datos de identidad, pertenencia organizacional, roles y metadatos de licencia mínimos necesarios.

---

## 3. Modelo Multi-Tenant y de Licenciamiento

![Modelo Multi-Tenant y Licenciamiento eWapp](../assets/03-multitenant-licensing-model.jpg)

ZITADEL provee una arquitectura multi-tenant de primer nivel que encaja exactamente con el modelo comercial de eWapp (productos propios + licenciamiento B2B/terceros).

### 3.1 Jerarquía de Entidades de Identidad

```mermaid
erDiagram
    INSTANCE ||--o{ ORGANIZATION : contiene
    ORGANIZATION ||--o{ USER_HUMAN : administra
    ORGANIZATION ||--o{ USER_MACHINE : administra
    ORGANIZATION ||--o{ PROJECT : posee
    ORGANIZATION ||--o{ ORG_POLICY : define
    PROJECT ||--o{ APPLICATION : expone
    PROJECT ||--o{ PROJECT_ROLE : define
    PROJECT ||--o{ PROJECT_GRANT : licencia_a
    ORGANIZATION ||--o{ PROJECT_GRANT : recibe_como_tenant
    PROJECT_GRANT ||--o{ USER_GRANT : asigna_roles_a
    USER_HUMAN ||--o{ USER_GRANT : posee
    USER_MACHINE ||--o{ USER_GRANT : posee
```

| Entidad ZITADEL | Rol en el Modelo eWapp | Ejemplos Concretos |
| :--- | :--- | :--- |
| **Instance** | Entorno aislado de eWapp Identity (`auth.ewapp.com.ar` en producción; `auth-stg.ewapp.com.ar` en staging). | Instancia Producción eWapp. |
| **Organization (Core)** | Organización propietaria de eWapp (`eWapp`). Aloja los **Proyectos** canónicos y usuarios internos de eWapp. | `eWapp` (gestionada en `terraform/main.tf`). |
| **Organization (Tenant / Partner)** | Espacio lógico aislado para cada empresa cliente B2B o tercero licenciado. Puede tener su propio dominio verificado, políticas de login, MFA, branding y federación IdP. | `Cliente Acme S.A.`, `Partner ISV Salud`. |
| **Project** | Unidad lógica de producto o suite licenciable. Define catálogo de roles, validaciones de pertenencia y aplicaciones vinculadas. | `eWapp Platform`, `eWapp Logistics`, `Partner POS Licenciado`. |
| **Project Role** | Permiso o perfil funcional dentro de un proyecto (agrupable en `group`). | `admin`, `user` (ya declarados en `terraform/main.tf`), `license_admin`, `auditor`, `api_reader`. |
| **Project Grant** | **Primitiva clave de licenciamiento:** contrato técnico mediante el cual la organización propietaria (`eWapp`) otorga a una organización cliente/tercero acceso a un **Proyecto** específico y a un **subconjunto autorizado de Roles** (p. ej. tier *Starter* vs *Enterprise*). | Grant de `eWapp Platform` hacia `Cliente Acme S.A.` habilitando roles `[user, reports_pro]`. |
| **Application** | Cliente técnico registrado dentro de un Proyecto (OIDC User Agent/Web/Native, API JWT/Basic, SAML 2.0). | `eWapp Web`, `eWapp Mobile`, `ThirdParty ERP Connector`. |
| **User Grant** | Asignación concreta de uno o más roles de un Proyecto (o de un *Project Grant*) a un usuario humano o *Service User*. | Usuario `maria@acme.com` recibe rol `admin` en el Project Grant de `eWapp Platform`. |

### 3.2 Modelo Diferenciado: Proyectos Propios vs. Terceros Licenciados

| Dimensión | Aplicación Propia de eWapp (1st-Party) | Aplicación de Tercero Licenciada por eWapp (3rd-Party / ISV) |
| :--- | :--- | :--- |
| **Organización dueña del Proyecto** | `eWapp` (Core). | `eWapp` (si eWapp controla el contrato de licencia) o Proyecto otorgado mediante **Project Grant** a la Org del tercero/cliente. |
| **Control de acceso obligatorio** | `has_project_check = true` y `project_role_check = true` *(recomendado activar en `terraform/main.tf`)*. | **Obligatorio** `has_project_check = true` y `project_role_check = true` para impedir accesos sin licencia activa. |
| **Tipo de cliente OIDC** | SPA/Web (`PKCE`, `NONE`), BFF Confidencial (`PRIVATE_KEY_JWT`), Mobile (`PKCE`). | Preferentemente **BFF Confidencial con Private Key JWT** o **OIDC PKCE** si es SPA; prohibido `dev_mode = true` en producción. |
| **Inyección de roles y licencia** | `access_token_role_assertion = true`, `id_token_role_assertion = true`. | Roles restringidos por **Project Grant** + Metadatos de licencia (plan, expiración, tenant) proyectados en claims vía ZITADEL Actions (Fase 3). |
| **Revocación / Kill Switch** | Desactivación de usuario o User Grant. | Suspensión o revocación del **Project Grant** bloquea instantáneamente nuevos logins y renovaciones de token para toda la organización licenciada. |
| **Branding y dominio de login** | Marca eWapp estándar (`auth.ewapp.com.ar`). | Opcional: `Label Policy` por organización (logo/colores del cliente) cuando el contrato comercial incluye white-label. |
| **Aislamiento de usuarios** | Usuarios B2C en Org `eWapp` o usuarios B2B en su Org cliente. | Cada cliente licenciado reside en su propia Org; los usuarios de la Org A jamás ven ni heredan permisos de la Org B. |

> [!NOTE]
> **Estado actual en `terraform/main.tf` (post-remediación Ronda 1):** el proyecto `eWapp Platform` ahora aplica por defecto `has_project_check = true`, `project_role_check = true`, política de login con Passkeys/TOTP (`zitadel_login_policy` con `force_mfa_local_only = true` y `ignore_unknown_usernames = true`) y soporte declarativo multi-tenant vía `var.licensed_orgs` (`zitadel_org.licensed` + `zitadel_project_grant.licensed`).

---

## 4. Actores y Matriz de Permisos (RBAC de Plataforma)

| Actor | Nivel de Permiso en ZITADEL | Responsabilidades Principales | Restricciones de Seguridad |
| :--- | :--- | :--- | :--- |
| **IAM Owner (eWapp Platform Admin)** | `IAM_OWNER` (Instancia) | Gestión global de la instancia, alta de organizaciones, políticas default, cuentas de servicio Terraform y respuesta a incidentes. | Máximo 2–3 personas nombradas; MFA/Passkey obligatorio; prohibido uso cotidiano sin break-glass documentado. |
| **Terraform Automation SA** | Service User (`IAM_OWNER` o `ORG_OWNER`) | Aprovisionamiento declarativo de organizaciones, políticas, proyectos, roles y apps OIDC (`terraform/`). | Autenticación exclusiva con JSON Key (Private Key JWT) almacenado fuera de git (`secrets/`, `chmod 600`). |
| **Org Owner (Cliente / Partner)** | `ORG_OWNER` (su Org únicamente) | Alta/baja de usuarios de su empresa, asignación de roles dentro de los *Project Grants* contratados, configuración de su IdP corporativo. | Cero visibilidad sobre otras organizaciones ni capacidad de auto-concederse proyectos no licenciados. |
| **Project Owner (Squad Lead eWapp)** | `PROJECT_OWNER` (su Proyecto) | Definición de roles del producto, registro de apps OIDC/SAML en staging y definición de callbacks vía PR en Terraform. | Cambios productivos revisados por PR y aplicados por pipeline/Terraform. |
| **Auditor / Seguridad** | `IAM_OWNER_VIEWER` / `ORG_OWNER_VIEWER` | Revisión de eventos, sesiones, políticas y grants en modo solo lectura. | Sin permisos de escritura ni exportación de secretos. |
| **Usuario Final (End User)** | Usuario Humano + `User Grants` | Autenticación SSO, gestión de su perfil, contraseña, Passkeys/MFA y cierre de sesiones. | Sujeto a política de contraseñas (`min_length=12`, mayúscula, minúscula, número, símbolo) y lockout (`5` intentos). |
| **Aplicación / Servicio (M2M)** | Service User (`Machine`) | Integración backend-a-backend, sincronización de licencias, introspección de tokens. | Private Key JWT con rotación periódica; mínimo privilegio por proyecto. |

---

## 5. Catálogo de Casos de Uso Funcionales

| ID | Caso de Uso | Actores | Flujo Funcional Resumido | Estado Actual |
| :--- | :--- | :--- | :--- | :--- |
| **UC-01** | **Inicio de Sesión SSO (Web / Mobile)** | Usuario Final, App 1P/3P, Login V2, ZITADEL API | La app redirige a `/oauth/v2/authorize` con PKCE S256 → Login V2 (`/ui/v2/login`) autentica y verifica MFA → ZITADEL emite `code` → la app canjea por ID/Access/Refresh tokens firmados RS256. | **Implementado** |
| **UC-02** | **Navegación Cross-App sin Re-login** | Usuario Final, App A, App B | Tras autenticarse en App A, el usuario abre App B (propia o licenciada). La sesión activa en `auth.ewapp.com.ar` emite tokens para App B si existe Project/User Grant válido. | **Implementado** |
| **UC-03** | **Cierre de Sesión Global (Single Logout)** | Usuario Final, App, ZITADEL | La app invoca `/oidc/v1/end_session` con `id_token_hint` y `post_logout_redirect_uri` validada → Login V2 confirma y revoca la sesión en ZITADEL. | **Implementado** |
| **UC-04** | **Recuperación de Contraseña y Verificación Email** | Usuario Final, ZITADEL, SMTP Relay | Usuario solicita reset en Login V2 → ZITADEL envía código/enlace vía SMTP TLS (`SMTP_HOST` en `.env`, p. ej. Brevo puerto 587) → usuario define nueva clave conforme política. | **Implementado** |
| **UC-05** | **Bloqueo ante Fuerza Bruta (Lockout)** | Atacante / Usuario, Nginx, Traefik, ZITADEL | Nginx limita 20 req/min en endpoints de token/sesión, Traefik aplica rate limit en `/ui/v2/login` (60/min avg, 120 burst) y ZITADEL bloquea cuenta tras 5 intentos fallidos de clave u OTP (`terraform/main.tf`). | **Implementado** |
| **UC-06** | **Onboarding de App Propia (1st-Party)** | Squad eWapp, Platform Admin | El equipo abre PR modificando `terraform/` para registrar proyecto/roles/OIDC app y URIs → `terraform plan/apply` aprovisiona `client_id` → app consume OIDC Discovery. | **Parcial (starter IaC)** |
| **UC-07** | **Alta de Cliente B2B y Licenciamiento (Project Grant)** | Comercial/Operaciones, Platform Admin, Org Owner | Se crea Organización cliente → se emite `zitadel_project_grant` con roles del tier contratado → Org Owner asigna usuarios dentro del cupo → usuarios ingresan a la app licenciada. | **Planificado (Fase 1–3)** |
| **UC-08** | **Suspensión / Revocación de Licencia (Kill Switch)** | Operaciones / Billing eWapp, ZITADEL | Ante mora o fin de contrato, se desactiva/elimina el *Project Grant* y se revocan sesiones activas. Con Access Tokens cortos (5–15 min) o introspección en gateways críticos, el corte es efectivo casi en tiempo real. | **Planificado (Fase 1–3)** |
| **UC-09** | **Integración de App de Tercero Licenciada (ISV)** | Partner 3P, Arquitecto eWapp | Partner completa evaluación de seguridad → recibe credenciales de sandbox y luego producción → valida tokens vía JWKS (`/.well-known/openid-configuration`) y enforces claims de proyecto/rol. | **Documentado / Planificado** |
| **UC-10** | **Autenticación M2M (Backend-a-Backend)** | Servicio eWapp / Partner, ZITADEL | Servicio firma JWT con su clave privada (Service User) → solicita Access Token en `/oauth/v2/token` (`urn:ietf:params:oauth:grant-type:jwt-bearer` o `client_credentials`) → invoca API protegida. | **Soportado por ZITADEL** |
| **UC-11** | **Federación de IdP Corporativo (BYO-IdP)** | Org Owner Cliente, IdP Externo (Entra/Google/SAML) | Se configura IdP en la Organización del cliente y se asocia a su dominio de email (`@empresa.com`) → Login V2 enruta automáticamente al IdP del cliente (*Home Realm Discovery*). | **Soportado / Fase 3** |
| **UC-12** | **Auditoría y Trazabilidad de Accesos** | Auditor / Cliente Enterprise | Consulta de eventos de login, cambios de rol, creación de tokens y fallos desde el EventStore de ZITADEL y logs estructurados centralizados (SIEM). | **Parcial (stdout local)** |

---

## 6. Ciclo de Vida de una Licencia (Estado Funcional)

```mermaid
stateDiagram-v2
    [*] --> Evaluacion: Solicitud de Proyecto / Partner
    Evaluacion --> Sandbox: Alta en Staging (OIDC Test)
    Sandbox --> Activa: Aprobación Seguridad + Project Grant Prod
    Activa --> Modificada: Upgrade / Downgrade de Tier (Roles Grant)
    Modificada --> Activa: Claims actualizados en siguiente token
    Activa --> Suspendida: Mora / Incidente de Seguridad (Desactivar Grant)
    Suspendida --> Activa: Regularización + Reactivación Grant
    Suspendida --> Revocada: Baja Definitiva (Eliminar Grant + Revocar Sesiones)
    Activa --> Revocada: Fin de Contrato
    Revocada --> [*]
```

### Reglas de Negocio Clave para Aplicaciones Licenciadas

1. **Vigencia de Access Token corta:** toda aplicación que dependa de licenciamiento comercial debe operar con Access Tokens de vida corta (5 a 15 minutos) y Refresh Tokens con rotación automática; así una revocación de licencia surte efecto dentro de minutos sin necesidad de consultar la base en cada request HTTP.
2. **Validación estricta de `project_roles` y `org_id`:** ninguna aplicación licenciada puede aceptar un token únicamente porque la firma RS256 sea válida; debe verificar obligatoriamente `iss == "https://auth.ewapp.com.ar"`, `aud` conteniendo su `client_id` o `project_id`, y la existencia del rol esperado en `urn:zitadel:iam:org:project:{projectId}:roles`.
3. **Principio de separación de ambientes:** los clientes de desarrollo/staging jamás pueden registrar `http://localhost` ni `dev_mode = true` en la instancia de producción `auth.ewapp.com.ar`.
4. **Control de asientos (Seat Enforcement):** en Fase 1–2 se audita periódicamente el conteo de `User Grants` por `Project Grant` vía API de ZITADEL; en Fase 3 se automatiza el límite duro mediante el *Licensing Control Plane* y *ZITADEL Actions*.

---

## 7. Matriz de Requisitos Funcionales y No Funcionales

### 7.1 Requisitos Funcionales (RF)

| ID | Requisito | Prioridad | Estado Actual | Referencia Técnica |
| :--- | :--- | :---: | :---: | :--- |
| **RF-01** | Autenticación SSO basada en OIDC 1.0 / OAuth 2.1 con PKCE obligatorio para clientes públicos. | P0 | **Cumplido** | `terraform/main.tf`, ZITADEL v4.13.0 |
| **RF-02** | Soporte SAML 2.0 para integraciones enterprise legacy. | P1 | **Cumplido (habilitado en routing)** | `docker-compose.yml#L140`, `traefik/dynamic.yml` |
| **RF-03** | Interfaz de Login moderna desacoplada (Login V2) en `/ui/v2/login`. | P0 | **Cumplido** | `zitadel-login` (`Next.js`), `docker-compose.yml#L136-L140` |
| **RF-04** | Políticas de complejidad de contraseña (`>=12` chars, mayúscula, minúscula, número, símbolo) y lockout (`5` intentos). | P0 | **Cumplido (en IaC)** | `terraform/main.tf#L8-L21` |
| **RF-05** | Notificaciones transaccionales por email con TLS (verificación, reset, alertas). | P0 | **Cumplido (configurable)** | `docker-compose.yml#L143-L148`, `.env.example#L84-L89` |
| **RF-06** | Emisión de roles de proyecto en ID Token y Access Token JWT. | P0 | **Cumplido** | `terraform/main.tf#L58-L61` |
| **RF-07** | Bloqueo de login sin grant de proyecto/rol (`has_project_check`, `project_role_check`). | P0 | **Cumplido (`true` por defecto)** | `terraform/main.tf` (cierre **AUD-009**) |
| **RF-08** | Aprovisionamiento multi-tenant automatizado (`zitadel_org` + `zitadel_project_grant`) para terceros licenciados. | P0 | **Cumplido (IaC `licensed_orgs`)** | `terraform/main.tf` (`zitadel_project_grant.licensed`) |
| **RF-09** | Política de MFA obligatoria para administradores y configurable por organización cliente (TOTP compatible con Google Authenticator y Apple Passwords / Passkeys). | P0 | **Cumplido en IaC** | `terraform/main.tf` (`zitadel_login_policy.ewapp`) |
| **RF-10** | Claims personalizados de licencia (`license_tier`, `license_exp`, `tenant_code`) en JWT. | P1 | **Planificado (Fase 3)** | ZITADEL Actions v2 |
| **RF-11** | Federación BYO-IdP (Google, Microsoft Entra ID, SAML 2.0) por organización cliente. | P1 | **Planificado (Fase 3)** | Recursos `zitadel_org_idp_*` |
| **RF-12** | Personalización visual (branding/white-label) por organización licenciada. | P2 | **Planificado (Fase 3)** | Recurso `zitadel_label_policy` |
| **RF-13** | Autenticación 2FA multicanal opcional vía WhatsApp Cloud API con fallback automático a SMS, Email OTP y segmentación por tier de licencia. | P2 | **Diseñado (Etapas 1–4)** | [Estrategia MFA Multicanal](../technical/04-estrategia-mfa-multicanal-whatsapp-sms-totp.md) |

### 7.2 Requisitos No Funcionales (RNF)

| ID | Categoría | Objetivo | Estado Actual | Brecha / Plan |
| :--- | :--- | :--- | :--- | :--- |
| **RNF-01** | **Disponibilidad (SLO)** | 99.9% (Fase 1) → 99.95% (Fase 2) → 99.99% (Fase 4). | Single-host (~99.5% con cortes en updates). | Ver [Plan de Escalabilidad](../scalability/01-plan-escalabilidad-y-roadmap.md). |
| **RNF-02** | **Latencia de Autenticación** | p95 `< 300 ms` en `/oauth/v2/token` y `/oauth/v2/keys`; p95 `< 800 ms` en Login V2. | Sin dashboard/SLO tracking activo aún. | Incorporar Grafana + métricas p95 Traefik/ZITADEL. |
| **RNF-03** | **Seguridad de Transporte** | TLS 1.2/1.3 moderno con HSTS preload en perímetro; TLS interno en despliegues multi-nodo. | Perímetro Nginx TLS 1.2/1.3 + HSTS; red interna Docker sin TLS. | Habilitar TLS Postgres/ZITADEL en Fase 2. |
| **RNF-04** | **Recuperación (RPO / RTO)** | Fase 1: RPO ≤ 24h (15m con PITR), RTO ≤ 30 min. Fase 2+: RPO ≤ 5 min, RTO ≤ 10 min. | Backup diario `pg_dump` (RPO 24h); simulacro DR mensual automatizado. | Activar WAL archiving / pgBackRest en Fase 1. |
| **RNF-05** | **Confidencialidad de Backups** | 100% de backups locales y offsite cifrados asimétricamente (`age`) con clave privada offline. | Soportado pero deshabilitado por defecto (`BACKUP_ENCRYPTION_REQUIRED=false`). | Exigir `BACKUP_ENCRYPTION_REQUIRED=true` en prod. |
| **RNF-06** | **Observabilidad y Alertas** | Métricas scrapeadas + alertas ruteadas en <2 min a canal de guardia. | Prometheus + Alertmanager + Blackbox Exporter + 7 reglas activos (`v1.1.1+`). | Configurar URL de webhook real en `observability/alertmanager.yml` y sumar Grafana. |
| **RNF-07** | **Auditabilidad y Retención** | Retención inmutable ≥ 365 días de logs de autenticación y cambios IAM. | Logs locales `json-file` (100 MB/contenedor). | Shipping a Loki/SIEM en Fase 2. |

---

## 8. Documentos Relacionados

- [Guía de Integración de Aplicaciones (1st-Party y 3rd-Party)](./02-guia-integracion-aplicaciones.md)
- [Arquitectura Técnica y ADRs](../technical/01-arquitectura-tecnica.md)
- [Estrategia MFA Multicanal (TOTP Google/Apple, WhatsApp y SMS)](../technical/04-estrategia-mfa-multicanal-whatsapp-sms-totp.md)
- [Seguridad, Amenazas STRIDE y Hardening](../technical/02-seguridad-y-hardening.md)
- [Auditoría Integral de Plataforma](../audits/01-auditoria-integral-tecnica-seguridad-operativa.md)
- [Plan de Escalabilidad y Roadmap](../scalability/01-plan-escalabilidad-y-roadmap.md)
