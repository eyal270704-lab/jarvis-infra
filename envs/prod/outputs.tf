output "app_url" {
  value = module.edge.app_url
}

output "ssh_host" {
  value = module.edge.ssh_host
}

output "ntfy_url" {
  value = module.edge.ntfy_url
}

output "vps_role_arn" {
  value = module.identity.role_arn
}

output "server_ipv4" {
  value     = module.vps.ipv4
  sensitive = true # public repo, public Actions logs; read it with: terraform output -raw server_ipv4
}

output "media_bucket_name" {
  value = module.media.bucket_name
}

output "pc_queue_url" {
  value = module.pc_queue.queue_url
}

# For the PC install (certreq, aws_signing_helper, the jarvis-pc AWS profile).
# None of it is secret.
output "pc_role_arn" {
  value = module.pc_identity.pc_role_arn
}

output "pc_profile_arn" {
  value = module.pc_identity.pc_profile_arn
}

output "trust_anchor_arn" {
  value = module.identity.trust_anchor_arn
}

output "ca_cert_pem" {
  description = "The Roles Anywhere CA certificate (public)."
  value       = module.identity.ca_cert_pem
}

output "pc_client_cert_pem" {
  description = "The PC's certificate (public), signed from pc_csr_pem; null until a CSR is given."
  value       = module.pc_identity.pc_client_cert_pem
}

# M7 (docs/adr/0007). None of it is secret.
output "agent_role_arn" {
  value = module.agent_identity.role_arn
}

output "agent_profile_arn" {
  value = module.agent_identity.profile_arn
}

output "agent_package_bucket" {
  description = "Where the researcher's code zip goes (aws s3 cp)."
  value       = module.agentcore.package_bucket
}

output "agent_runtime_arn" {
  description = "null until AGENT_PACKAGE_KEY is set."
  value       = module.agentcore.runtime_arn
}

output "agent_gateway_url" {
  value = module.agentcore.gateway_url
}

output "agent_vector_bucket" {
  value = module.vectors.bucket_name
}

output "agent_vector_index" {
  value = module.vectors.index_name
}

# M8 (watchdog).
output "watchdog_alerts_topic_arn" {
  value = module.watchdog.alerts_topic_arn
}

output "watchdog_dashboard" {
  value = module.watchdog.dashboard_name
}

# M9 9.2 (docs/adr/0008). Public values. After #24 lands its exact SourceArn
# becomes a list of both ARNs: the old anchor and offline_trust_anchor_arn.
output "offline_trust_anchor_arn" {
  description = "The offline CA's trust anchor; null until offline_ca_cert_pem is set. aws_signing_helper --trust-anchor-arn for the moved identities."
  value       = module.identity.offline_trust_anchor_arn
}

output "offline_leaf_certs_pem" {
  description = "The leaf certificates signed offline, as given (public). Install each on its host next to the key made there."
  value       = var.offline_leaf_certs_pem
}

output "drill_role_arn" {
  description = "M9 9.7 drill role (no permissions); null unless drill_enabled."
  value       = module.identity.drill_role_arn
}

output "drill_profile_arn" {
  description = "M9 9.7 drill profile; null unless drill_enabled."
  value       = module.identity.drill_profile_arn
}
