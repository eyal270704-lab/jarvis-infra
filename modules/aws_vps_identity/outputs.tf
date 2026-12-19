output "trust_anchor_arn" {
  value = aws_rolesanywhere_trust_anchor.this.arn
}

output "profile_arn" {
  value = aws_rolesanywhere_profile.this.arn
}

output "role_arn" {
  value = aws_iam_role.this.arn
}

output "client_cert_pem" {
  description = "Public. Also written to SSM on every renewal."
  value       = tls_locally_signed_cert.client.cert_pem
}

output "client_key_pem" {
  description = "The server's Roles Anywhere key. Goes into cloud-init only."
  value       = tls_private_key.client.private_key_pem
  sensitive   = true
}

# The CA, for identities that share this trust anchor (modules/aws_pc_identity:
# one CA, more certificates). The key is sensitive and already lives in state.
output "ca_cert_pem" {
  description = "Public. The Roles Anywhere trust anchor's CA certificate."
  value       = tls_self_signed_cert.ca.cert_pem
}

output "ca_private_key_pem" {
  description = "Signs certificates for the other Roles Anywhere identities (PC, bridge). State only."
  value       = tls_private_key.ca.private_key_pem
  sensitive   = true
}

output "ca_common_name" {
  description = "The issuer CN the roles' trust policies pin."
  value       = local.ca_common_name
}

output "role_name" {
  value = aws_iam_role.this.name
}

output "offline_trust_anchor_arn" {
  description = "The offline CA's trust anchor (M9 9.2); null until offline_ca_cert_pem is set."
  value       = one(aws_rolesanywhere_trust_anchor.offline[*].arn)
}

output "drill_role_arn" {
  description = "The no-permission drill role (M9 9.7); null unless drill_enabled."
  value       = one(aws_iam_role.drill[*].arn)
}

output "drill_profile_arn" {
  description = "The drill profile; null unless drill_enabled."
  value       = one(aws_rolesanywhere_profile.drill[*].arn)
}

output "offline_crl_arn" {
  description = "The imported CRL (M9 9.3); null until offline_crl_pem is set."
  value       = one(aws_rolesanywhere_crl.offline[*].arn)
}
