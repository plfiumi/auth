output "org_id" {
  description = "Primary ZITADEL Organization ID."
  value       = zitadel_org.ewapp.id
}

output "project_id" {
  description = "Primary ZITADEL Project ID."
  value       = zitadel_project.ewapp.id
}

output "web_oidc_client_id" {
  description = "OIDC Client ID for the web application."
  value       = zitadel_application_oidc.web.client_id
}

output "licensed_org_ids" {
  description = "Map of licensed tenant keys to ZITADEL Organization IDs."
  value       = { for k, org in zitadel_org.licensed : k => org.id }
}

output "licensed_project_grant_ids" {
  description = "Map of licensed tenant keys to ZITADEL Project Grant IDs."
  value       = { for k, grant in zitadel_project_grant.licensed : k => grant.id }
}
