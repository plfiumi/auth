# Infrastructure-as-Code for eWapp Identity Platform (ZITADEL).
# Manages Organization, login/MFA/password/lockout policies, Project with strict grant/role checks,
# Roles, an OIDC PKCE Web App, and declarative multi-tenant Project Grants for licensed third-parties.

resource "zitadel_org" "ewapp" {
  name = var.org_name
}

resource "zitadel_login_policy" "ewapp" {
  org_id                        = zitadel_org.ewapp.id
  user_login                    = true
  allow_register                = var.allow_self_registration
  allow_external_idp            = true
  force_mfa                     = var.force_mfa
  force_mfa_local_only          = var.force_mfa_local_only
  passwordless_type             = "PASSWORDLESS_TYPE_ALLOWED"
  hide_password_reset           = false
  ignore_unknown_usernames      = true
  allow_domain_discovery        = true
  disable_login_with_email      = false
  disable_login_with_phone      = true
  default_redirect_uri          = var.default_redirect_uri
  password_check_lifetime       = "240h0m0s"
  external_login_check_lifetime = "240h0m0s"
  mfa_init_skip_lifetime        = "168h0m0s"
  second_factor_check_lifetime  = "24h0m0s"
  multi_factor_check_lifetime   = "24h0m0s"
  second_factors                = ["SECOND_FACTOR_TYPE_OTP", "SECOND_FACTOR_TYPE_U2F"]
  multi_factors                 = ["MULTI_FACTOR_TYPE_U2F_WITH_VERIFICATION"]
}

resource "zitadel_password_complexity_policy" "ewapp" {
  org_id        = zitadel_org.ewapp.id
  min_length    = 12
  has_uppercase = true
  has_lowercase = true
  has_number    = true
  has_symbol    = true
}

resource "zitadel_lockout_policy" "ewapp" {
  org_id                = zitadel_org.ewapp.id
  max_password_attempts = 5
  max_otp_attempts      = 5
}

resource "zitadel_project" "ewapp" {
  name                   = var.project_name
  org_id                 = zitadel_org.ewapp.id
  project_role_assertion = true
  project_role_check     = var.project_role_check
  has_project_check      = var.has_project_check
}

resource "zitadel_project_role" "admin" {
  org_id       = zitadel_org.ewapp.id
  project_id   = zitadel_project.ewapp.id
  role_key     = "admin"
  display_name = "Administrator"
  group        = "core"
}

resource "zitadel_project_role" "user" {
  org_id       = zitadel_org.ewapp.id
  project_id   = zitadel_project.ewapp.id
  role_key     = "user"
  display_name = "Standard User"
  group        = "core"
}

resource "zitadel_application_oidc" "web" {
  org_id                      = zitadel_org.ewapp.id
  project_id                  = zitadel_project.ewapp.id
  name                        = var.web_app_name
  redirect_uris               = var.oidc_redirect_uris
  post_logout_redirect_uris   = var.oidc_post_logout_redirect_uris
  response_types              = ["OIDC_RESPONSE_TYPE_CODE"]
  grant_types                 = ["OIDC_GRANT_TYPE_AUTHORIZATION_CODE", "OIDC_GRANT_TYPE_REFRESH_TOKEN"]
  app_type                    = "OIDC_APP_TYPE_USER_AGENT"
  auth_method_type            = "OIDC_AUTH_METHOD_TYPE_NONE"
  version                     = "OIDC_VERSION_1_0"
  access_token_type           = "OIDC_TOKEN_TYPE_JWT"
  access_token_role_assertion = true
  id_token_role_assertion     = true
  id_token_userinfo_assertion = true
  dev_mode                    = false
}

# Multi-tenant licensing: customer / third-party organizations granted access to eWapp projects
resource "zitadel_org" "licensed" {
  for_each = var.licensed_orgs
  name     = each.value.name
}

resource "zitadel_project_grant" "licensed" {
  for_each       = var.licensed_orgs
  org_id         = zitadel_org.ewapp.id
  project_id     = zitadel_project.ewapp.id
  granted_org_id = zitadel_org.licensed[each.key].id
  role_keys      = each.value.role_keys

  depends_on = [
    zitadel_project_role.admin,
    zitadel_project_role.user,
  ]
}

# Optional instance-level email provider wired to the internal mail-relay sidecar.
# Upstream delivery provider (brevo / brevo-smtp / smtp / log) is controlled via MAIL_PROVIDER in .env.
resource "zitadel_email_provider_smtp" "mail_relay" {
  count = var.manage_email_provider ? 1 : 0

  host             = var.mail_relay_host
  sender_address   = var.mail_sender_address
  sender_name      = var.mail_sender_name
  reply_to_address = var.mail_reply_to_address
  tls              = var.mail_relay_tls
  user             = var.mail_relay_user
  password         = var.mail_relay_password
  description      = "eWapp Internal Mail Relay"
  set_active       = true
}
