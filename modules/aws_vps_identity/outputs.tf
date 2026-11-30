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
