# Guía de Integración de Aplicaciones (Apps Propias y Terceros Licenciados)

> **Issuer de Producción:** `https://auth.ewapp.com.ar`  
> **Protocolos soportados:** OpenID Connect (OIDC 1.0) / OAuth 2.1, SAML 2.0, ZITADEL API v2 (REST / gRPC)  
> **Audiencia:** Equipos de desarrollo internos de eWapp y equipos técnicos de terceros licenciados (ISVs / Partners)

![Flujos Criptográficos y Defensa en Profundidad](../assets/04-auth-security-flows.jpg)

---

## 1. Matriz de Decisión: ¿Qué Flujo de Autenticación Usar?

Antes de solicitar credenciales en `auth.ewapp.com.ar`, selecciona el patrón correcto según la arquitectura de tu aplicación:

| Tipo de Aplicación | Tipo OIDC en ZITADEL | Flujo Recomendado | Método de Autenticación | Notas Obligatorias |
| :--- | :--- | :--- | :--- | :--- |
| **SPA (React, Vue, Angular)** | `OIDC_APP_TYPE_USER_AGENT` | Authorization Code + **PKCE (S256)** | `OIDC_AUTH_METHOD_TYPE_NONE` | Nunca guardar `client_secret` en frontend. Usar *Refresh Token Rotation* o preferir patrón BFF para apps de alta sensibilidad. |
| **Web SSR / BFF (Next.js, Nuxt, .NET, Rails)** | `OIDC_APP_TYPE_WEB` | Authorization Code + **PKCE (S256)** | `OIDC_AUTH_METHOD_TYPE_PRIVATE_KEY_JWT` *(preferido)* o `BASIC` | Sesión del navegador en cookie `HttpOnly`, `Secure`, `SameSite=Lax`. Tokens OAuth permanecen en el servidor. |
| **App Móvil Nativa (iOS / Android / Flutter)** | `OIDC_APP_TYPE_NATIVE` | Authorization Code + **PKCE (S256)** | `OIDC_AUTH_METHOD_TYPE_NONE` | Usar *Custom URI Scheme* / *Universal Links* (RFC 8252 / AppAuth). Prohibido WebView embebido. |
| **API / Microservicio (Resource Server)** | `API` (`JWT` o `BASIC`) | Validación de Bearer JWT vía **JWKS** (o Introspección) | `PRIVATE_KEY_JWT` (para introspección) | Validar siempre `iss`, `aud`, `exp`, firma `RS256` y claims de roles del proyecto. |
| **Backend-a-Backend (M2M / Cron / Webhook)** | Service User (`Machine`) | `client_credentials` o `jwt-bearer` | **Private Key JWT** (JSON Key) | Evitar PATs estáticos de larga vida; rotar llaves cada 90–180 días. |
| **Software Enterprise Legacy** | Aplicación **SAML 2.0** | SAML 2.0 SP-Initiated SSO (HTTP-Redirect / HTTP-POST) | Certificado X.509 | Configurar metadatos SP y URL de ACS HTTPS exclusivamente. |

> [!CAUTION]
> **Flujos prohibidos en eWapp:** el flujo *Implicit* (`response_type=token`), el flujo *Resource Owner Password Credentials (ROPC)* y los *Redirect URIs* con wildcards (`*`) o HTTP plano (`http://`) están **estrictamente prohibidos** en producción (`dev_mode = false`).

---

## 2. Endpoints Canónicos de `auth.ewapp.com.ar`

Toda integración OIDC debe inicializar su configuración automáticamente desde el documento de descubrimiento (*OIDC Discovery*) en lugar de hardcodear URLs individuales:

| Propósito | URL Canónica | Notas de Enrutamiento (Traefik / Nginx) |
| :--- | :--- | :--- |
| **OIDC Discovery** | `https://auth.ewapp.com.ar/.well-known/openid-configuration` | Fuente única de verdad de endpoints y algoritmos soportados. |
| **JWKS (Claves Públicas)** | `https://auth.ewapp.com.ar/oauth/v2/keys` | Cachear localmente en memoria (TTL recomendado: 15–60 min, con refresh automático ante `kid` desconocido). |
| **Authorization Endpoint** | `https://auth.ewapp.com.ar/oauth/v2/authorize` | Redirige al portal Login V2 (`/ui/v2/login/login?authRequest=...`). |
| **Token Endpoint** | `https://auth.ewapp.com.ar/oauth/v2/token` | Zona dedicada en Nginx `ewapp_auth_token` (`120r/m`, `burst=60`) optimizada para BFF/M2M y NAT corporativos. |
| **UserInfo Endpoint** | `https://auth.ewapp.com.ar/oidc/v1/userinfo` | Requiere `Bearer <access_token>` con scope `openid profile email`. |
| **Token Introspection** | `https://auth.ewapp.com.ar/oauth/v2/introspect` | Útil para verificación en tiempo real (revocación/licencia inmediata) desde Resource Servers. |
| **Token Revocation** | `https://auth.ewapp.com.ar/oauth/v2/revoke` | Revoca Refresh/Access Tokens al cerrar sesión o detectar compromiso. |
| **End Session (Logout)** | `https://auth.ewapp.com.ar/oidc/v1/end_session` | Redirige a `/ui/v2/login/logout?post_logout_redirect=...`. |
| **Login V2 UI** | `https://auth.ewapp.com.ar/ui/v2/login/` | Interfaz Next.js servida por `zitadel-login` (la raíz `/` reescribe internamente hacia aquí). |
| **SAML 2.0 Metadata** | `https://auth.ewapp.com.ar/saml/v2/metadata` | Metadatos IdP para Service Providers SAML 2.0. |
| **ZITADEL API v2 (REST/gRPC)** | `https://auth.ewapp.com.ar/v2/...` (alias `/api/...`) | El prefijo `/api` es removido por Traefik (`zitadel-strip-api`) antes de enrutar a `zitadel-api:8080`. |

---

## 3. Flujo Detallado: Authorization Code + PKCE (S256)

```mermaid
sequenceDiagram
    autonumber
    actor User as Usuario Final
    participant App as App Cliente (1P o 3P)
    participant Edge as Host Nginx + Traefik v3
    participant Login as ZITADEL Login V2 (:3000)
    participant API as ZITADEL API v4 (:8080)

    App->>App: Genera code_verifier (random) y<br/>code_challenge = BASE64URL(SHA256(verifier))
    App->>Edge: GET /oauth/v2/authorize?client_id=...&code_challenge=...&scope=openid profile email urn:zitadel:iam:org:project:roles
    Edge->>API: Proxy h2c (valida client_id, redirect_uri)
    API-->>User: 302 Redirect -> /ui/v2/login/login?authRequest={id}
    User->>Edge: GET /ui/v2/login/login?authRequest={id}
    Edge->>Login: Proxy HTTP (rate limit + security headers)
    Login->>API: Consulta authRequest (usando login-client.pat)
    User->>Login: Envía credenciales + MFA / Passkey
    Login->>API: Crea/verifica sesión y finaliza authRequest
    API-->>User: 302 Redirect -> https://app.../auth/callback?code={auth_code}&state={state}
    User->>App: Entrega authorization code y state
    App->>App: Verifica state anti-CSRF
    App->>Edge: POST /oauth/v2/token (code + code_verifier + redirect_uri)
    Edge->>API: Valida PKCE + emite tokens firmados RS256
    API-->>App: 200 OK { id_token, access_token, refresh_token, expires_in }
```

---

## 4. Contrato de Scopes y Claims JWT

### 4.1 Scopes Recomendados

Solicitar únicamente los scopes estrictamente necesarios:

```text
openid profile email offline_access urn:zitadel:iam:org:project:roles
```

- `openid profile email`: identidad base (`sub`, `name`, `given_name`, `family_name`, `email`, `email_verified`, `preferred_username`).
- `offline_access`: solicita `refresh_token` (solo si la app necesita renovar sesión sin interacción).
- `urn:zitadel:iam:org:project:roles`: incluye el mapa de roles asignados al usuario en el proyecto.
- `urn:zitadel:iam:org:domain:primary:{domain}` *(opcional, multi-tenant B2B)*: fuerza el inicio de sesión en la Organización del cliente correspondiente (evita ambigüedad cuando un usuario pertenece a múltiples organizaciones).
- `urn:zitadel:iam:org:id:{orgId}` *(opcional)*: restringe la autenticación a un `org_id` exacto.
- `urn:zitadel:iam:org:project:id:{projectId}:aud` *(opcional)*: agrega el `projectId` al claim `aud` del Access Token cuando una app cliente consume una API de otro proyecto.

### 4.2 Estructura de un Access Token JWT de eWapp

```json
{
  "iss": "https://auth.ewapp.com.ar",
  "sub": "294817263544019283",
  "aud": [
    "294817263500112233@ewapp_platform",
    "294817263500112200"
  ],
  "iat": 1797100000,
  "exp": 1797100900,
  "auth_time": 1797099980,
  "client_id": "294817263500112233@ewapp_platform",
  "urn:zitadel:iam:user:resourceowner:id": "294817263500000001",
  "urn:zitadel:iam:user:resourceowner:name": "Cliente Acme S.A.",
  "urn:zitadel:iam:user:resourceowner:primary_domain": "acme.ewapp.com.ar",
  "urn:zitadel:iam:org:project:roles": {
    "admin": {
      "294817263500000001": "acme.ewapp.com.ar"
    },
    "user": {
      "294817263500000001": "acme.ewapp.com.ar"
    }
  }
}
```

### 4.3 Reglas Obligatorias de Validación en Backend (Resource Servers)

Todo backend (propio o de tercero licenciado) **DEBE** ejecutar estas 6 comprobaciones en cada request autenticado:

1. **Firma criptográfica:** verificar contra `https://auth.ewapp.com.ar/oauth/v2/keys` aceptando exclusivamente algoritmos asimétricos permitidos (`RS256`). Rechazar `alg: none` y `HS256`.
2. **Issuer (`iss`):** coincidencia exacta con `https://auth.ewapp.com.ar`.
3. **Audience (`aud`):** verificar que contenga el `project_id` o `client_id` asignado a tu aplicación (previene ataques *confused deputy* donde un token de la App A intenta usarse contra la API de la App B).
4. **Vigencia (`exp` y `nbf`):** token no expirado (tolerancia máxima de *clock skew*: 30 segundos).
5. **Contexto de Tenant (`urn:zitadel:iam:user:resourceowner:id`):** aislar todas las consultas a base de datos usando el `org_id` del token, jamás confiando en un `tenant_id` enviado por el cliente en el body/header sin validarlo contra los grants del token.
6. **Autorización de Rol / Licencia:** verificar que el claim `urn:zitadel:iam:org:project:roles` (o `urn:zitadel:iam:org:project:{projectId}:roles`) contenga el rol requerido para la organización activa del request.

---

## 5. Ejemplos de Referencia Listos para Producción

### 5.1 Middleware de Validación JWT en Node.js / TypeScript (`jose`)

```typescript
import { createRemoteJWKSet, jwtVerify, type JWTPayload } from 'jose';

const ISSUER = 'https://auth.ewapp.com.ar';
const EXPECTED_AUDIENCE = process.env.EWAPP_AUTH_PROJECT_ID!; // p.ej. Project ID asignado
const JWKS = createRemoteJWKSet(new URL(`${ISSUER}/oauth/v2/keys`));

export interface EwappAuthContext {
  userId: string;
  orgId: string;
  orgDomain: string;
  roles: string[];
  rawPayload: JWTPayload;
}

export async function verifyEwappBearerToken(
  authHeader: string | undefined,
  requiredRole?: string,
): Promise<EwappAuthContext> {
  if (!authHeader?.startsWith('Bearer ')) {
    throw new Error('Missing or malformed Authorization header');
  }

  const token = authHeader.slice('Bearer '.length).trim();
  const { payload } = await jwtVerify(token, JWKS, {
    issuer: ISSUER,
    audience: EXPECTED_AUDIENCE,
    algorithms: ['RS256'],
    clockTolerance: 30,
  });

  const orgId = String(payload['urn:zitadel:iam:user:resourceowner:id'] ?? '');
  const orgDomain = String(payload['urn:zitadel:iam:user:resourceowner:primary_domain'] ?? '');
  const rolesClaim =
    (payload['urn:zitadel:iam:org:project:roles'] as Record<string, Record<string, string>> | undefined) ?? {};

  // Extraer únicamente roles vigentes para la organización del usuario
  const roles = Object.entries(rolesClaim)
    .filter(([, orgMap]) => orgId && Object.prototype.hasOwnProperty.call(orgMap, orgId))
    .map(([roleKey]) => roleKey);

  if (requiredRole && !roles.includes(requiredRole)) {
    throw new Error(`Forbidden: missing required role '${requiredRole}' in org '${orgId}'`);
  }

  if (!payload.sub || !orgId) {
    throw new Error('Token missing required subject or organization context');
  }

  return {
    userId: payload.sub,
    orgId,
    orgDomain,
    roles,
    rawPayload: payload,
  };
}
```

### 5.2 Validación JWT en Python / FastAPI (`PyJWT` + `PyJWKClient`)

```python
import os
import jwt
from jwt import PyJWKClient
from fastapi import Depends, HTTPException, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer

ISSUER = "https://auth.ewapp.com.ar"
EXPECTED_AUDIENCE = os.environ["EWAPP_AUTH_PROJECT_ID"]
JWKS_CLIENT = PyJWKClient(f"{ISSUER}/oauth/v2/keys", cache_keys=True, lifespan=900)
BEARER_SCHEME = HTTPBearer(auto_error=True)


def get_current_identity(
    credentials: HTTPAuthorizationCredentials = Depends(BEARER_SCHEME),
) -> dict:
    token = credentials.credentials
    try:
        signing_key = JWKS_CLIENT.get_signing_key_from_jwt(token)
        payload = jwt.decode(
            token,
            signing_key.key,
            algorithms=["RS256"],
            issuer=ISSUER,
            audience=EXPECTED_AUDIENCE,
            leeway=30,
        )
    except jwt.PyJWTError as exc:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid or expired eWapp identity token",
        ) from exc

    org_id = payload.get("urn:zitadel:iam:user:resourceowner:id")
    roles_map = payload.get("urn:zitadel:iam:org:project:roles", {})
    org_roles = [
        role for role, grants in roles_map.items()
        if isinstance(grants, dict) and org_id in grants
    ]

    if not payload.get("sub") or not org_id:
        raise HTTPException(
            status_code=status.HTTP_403_FORBIDDEN,
            detail="Incomplete identity or tenant context",
        )

    return {
        "sub": payload["sub"],
        "org_id": org_id,
        "roles": org_roles,
    }
```

### 5.3 Autenticación M2M (Private Key JWT) desde Bash / CI

Para procesos backend que consumen APIs protegidas de eWapp sin intervención humana, ZITADEL soporta **JWT Profile Grant** (`urn:ietf:params:oauth:grant-type:jwt-bearer`):

1. Cargar el archivo JSON Key del *Service User* desde el gestor de secretos (nunca en el repositorio).
2. Construir y firmar un JWT de aserción (`RS256`, `kid = keyId`, `iss = userId`, `sub = userId`, `aud = "https://auth.ewapp.com.ar"`, `exp = now + 300s`).
3. Intercambiar la aserción en `/oauth/v2/token`:

```bash
# Intercambio de JWT Assertion firmado por Access Token M2M
curl -fsS -X POST "https://auth.ewapp.com.ar/oauth/v2/token" \
  -H "Content-Type: application/x-www-form-urlencoded" \
  --data-urlencode "grant_type=urn:ietf:params:oauth:grant-type:jwt-bearer" \
  --data-urlencode "scope=openid urn:zitadel:iam:org:project:id:<TARGET_PROJECT_ID>:aud" \
  --data-urlencode "assertion=<SIGNED_CLIENT_JWT_ASSERTION>"
```

### 5.4 Verificación Rápida de Conectividad desde tu Entorno (WSL / Linux)

```bash
# 1. Confirmar documento de descubrimiento OIDC
curl -fsS https://auth.ewapp.com.ar/.well-known/openid-configuration | python3 -m json.tool

# 2. Confirmar llaves públicas JWKS activas
curl -fsS https://auth.ewapp.com.ar/oauth/v2/keys | python3 -m json.tool
```

---

## 6. Proceso de Onboarding de Nuevas Aplicaciones

### 6.1 Aplicaciones Propias de eWapp (1st-Party)

```mermaid
flowchart LR
    A["1. Definir Roles &<br/>Redirect URIs"] --> B["2. Abrir PR en<br/>terraform/"]
    B --> C["3. Revisión de<br/>Seguridad + CI"]
    C --> D["4. terraform apply<br/>en Staging"]
    D --> E["5. Pruebas E2E<br/>OIDC / Logout"]
    E --> F["6. Promoción a<br/>Producción"]
```

**Checklist para squads internos:**
- [ ] Definir `project_name`, catálogo mínimo de roles (`role_key`, `display_name`, `group`), `app_type` y `auth_method_type`.
- [ ] Habilitar `has_project_check = true` y `project_role_check = true` en el proyecto correspondiente.
- [ ] Declarar `redirect_uris` y `post_logout_redirect_uris` exactas (HTTPS obligatorio en producción).
- [ ] Configurar caché de JWKS con TTL ≥ 15 minutos y manejo de rotación de `kid`.
- [ ] Validar comportamiento ante token expirado, rol revocado y logout global.

### 6.2 Aplicaciones de Terceros Licenciadas por eWapp (3rd-Party / ISV)

| Etapa | Responsable | Entregable / Verificación |
| :--- | :--- | :--- |
| **1. Solicitud Comercial y Técnica** | Producto / Comercial + Partner | Formulario con tipo de app, arquitectura (SPA/BFF/M2M), dominios HTTPS, volumen estimado de usuarios/RPS y tier de licencia. |
| **2. Revisión de Seguridad** | Seguridad / Plataforma eWapp | Verificación de cumplimiento OAuth 2.1 (PKCE obligatorio, sin secretos en frontend, validación de `iss`/`aud`/`org_id`, almacenamiento seguro de tokens). |
| **3. Alta en Entorno Sandbox** | Plataforma eWapp (Terraform) | Creación de Organización de pruebas + Project Grant + `client_id` en staging. |
| **4. Certificación de Integración** | Partner + QA eWapp | Prueba exitosa de: (a) Login SSO, (b) Lectura de roles/org, (c) Rechazo de usuario sin grant, (d) Corte de acceso tras revocar Project Grant, (e) Logout limpio. |
| **5. Paso a Producción** | Plataforma eWapp (Terraform) | Emisión de `client_id` productivo (y recepción de clave pública si usa Private Key JWT). Entrega segura de configuración (nunca por email plano si hay secreto). |
| **6. Operación Continua** | Ambos | Notificación de cambios de Redirect URIs, rotación periódica de llaves y monitoreo de cuotas / rate limits. |

---

## 7. Límites de Tasa (Rate Limits) y Buenas Prácticas para Integradores

Actualmente el perímetro de `auth.ewapp.com.ar` aplica protecciones de rate limiting en dos capas (`nginx/auth.ewapp.com.ar.conf.example` y `traefik/dynamic.yml`):

| Endpoint / Zona | Límite Actual (por IP origen) | Burst | Impacto en Integradores |
| :--- | :--- | :---: | :--- |
| `/oauth/v2/token` | **120 req/min** (Nginx `ewapp_auth_token`) | 60 | **Recomendación para backends BFF/M2M:** cachear Access Tokens hasta 60s antes de `exp`; para BFF de altísimo volumen se puede declarar allowlist `geo` en Nginx. |
| `/v2/sessions`, `SessionService` | **20 req/min** (Nginx `ewapp_auth_sensitive`) | 20 | Protección estricta contra fuerza bruta y credential stuffing sobre mutaciones de sesión. |
| `/ui/v2/login*` y `/` | **30 req/seg** (Nginx) + **60 req/min** (Traefik `zitadel-login-ratelimit`) | 60 / 120 | Usuarios detrás de un mismo NAT corporativo comparten cuota; coordinar con Plataforma eWapp si se esperan picos >60 logins/min desde una IP corporativa. |
| Resto de rutas (`/.well-known/*`, `/oauth/v2/keys`, API) | **30 req/seg** (Nginx `ewapp_auth_general`) | 60 | Cachear JWKS y Discovery para no consumir cuota innecesariamente. |

> [!TIP]
> **Exención controlada para BFF internos de eWapp:** en `nginx/auth.ewapp.com.ar.conf.example` está documentado el bloque `geo $ewapp_token_limit_key` para eximir subredes internas confiables de backends eWapp sin relajar la protección hacia Internet.

---

## 8. Resolución Rápida de Errores Frecuentes

| Síntoma / Error | Causa Probable | Solución |
| :--- | :--- | :--- |
| `invalid_redirect_uri` | La URL de callback difiere en esquema, barra final (`/`) o subdominio respecto de la registrada. | Verificar coincidencia exacta carácter por carácter en `terraform/main.tf` / Consola ZITADEL. |
| `HTTP 429 Too Many Requests` en `/oauth/v2/token` | Exceso de solicitudes de token o refresh en bucle desde la misma IP. | Implementar caché de Access Token en memoria/Redis y *backoff* exponencial ante errores `401`/`429`. |
| Token válido pero sin claim `urn:zitadel:iam:org:project:roles` | Faltó solicitar el scope `urn:zitadel:iam:org:project:roles` o el usuario no tiene `User Grant` en el proyecto. | Agregar el scope al request `/authorize` y confirmar el User Grant del usuario. |
| `401 Unauthorized` al validar JWT tras despliegue | Rotación de claves de firma en ZITADEL con caché JWKS sin refresco ante `kid` desconocido. | Configurar librería JWT para refrescar `/oauth/v2/keys` automáticamente cuando aparece un `kid` no cacheado. |
| Error `invalid_grant` en intercambio PKCE | `code_verifier` incorrecto, código ya utilizado o expirado, o `redirect_uri` distinta a la del paso `/authorize`. | Confirmar `code_challenge_method=S256` y que `code_verifier` se preserve por sesión sin sobrescribirse en pestañas paralelas. |
