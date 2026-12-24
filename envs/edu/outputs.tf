output "base_url" {
  value = module.app.base_url
}

output "database_private_ip" {
  description = "For the EDU_DATABASE_URL secret."
  value       = module.app.database_private_ip
}

output "image_repository" {
  value = module.app.image_repository
}

# The two values the app repository's deploy workflow needs. Neither is secret.
output "deploy_service_account" {
  value = module.app.deploy_service_account
}

output "workload_identity_provider" {
  value = module.app.workload_identity_provider
}
