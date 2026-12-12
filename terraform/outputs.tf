output "org_id" {
  description = "ZITADEL Organization ID."
  value       = zitadel_org.ewapp.id
}

output "project_id" {
  description = "ZITADEL Project ID."
  value       = zitadel_project.ewapp.id
}

output "web_oidc_client_id" {
  description = "OIDC Client ID for the web application."
  value       = zitadel_application_oidc.web.client_id
}
