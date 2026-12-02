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
  value = module.vps.ipv4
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
