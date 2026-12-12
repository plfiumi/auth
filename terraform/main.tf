# Starter Infrastructure-as-Code for eWapp Identity Platform (ZITADEL).
# Manages Organization, security policies, Project, Roles, and an OIDC PKCE Web App.

resource "zitadel_org" "ewapp" {
  name = var.org_name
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
  org_id                  = zitadel_org.ewapp.id
  max_password_attempts   = 5
  max_otp_attempts        = 5
}

resource "zitadel_project" "ewapp" {
  name                     = var.project_name
  org_id                   = zitadel_org.ewapp.id
  project_role_assertion   = true
  project_role_check       = false
  has_project_check        = false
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
