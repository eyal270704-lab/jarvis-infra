output "base_url" {
  description = "Where students and staff go (EDU_BASE_URL)."
  value       = local.base_url
}

output "run_host" {
  description = "The service's own run.app host name."
  value       = local.run_host
}

output "database_private_ip" {
  description = "For EDU_DATABASE_URL. Reachable only from the edu network."
  value       = google_sql_database_instance.this.private_ip_address
}

output "image_repository" {
  description = "Push images here: <this>/edu-agent:<commit>."
  value       = "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.images.repository_id}"
}

output "deploy_service_account" {
  description = "service_account of google-github-actions/auth in the app's deploy workflow."
  value       = google_service_account.deploy.email
}

output "workload_identity_provider" {
  description = "workload_identity_provider of google-github-actions/auth in the app's deploy workflow."
  value       = google_iam_workload_identity_pool_provider.app_repo.name
}
