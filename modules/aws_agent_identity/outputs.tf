output "role_arn" {
  value = aws_iam_role.agent.arn
}

output "profile_arn" {
  value = aws_rolesanywhere_profile.agent.arn
}

output "cert_b64" {
  description = "The agent's certificate, PEM base64-encoded on one line (SSM env value). Public, but handled like the key."
  value       = base64encode(tls_locally_signed_cert.agent.cert_pem)
  sensitive   = true
}

output "key_b64" {
  description = "The agent's private key, PEM base64-encoded on one line. Goes to SSM only."
  value       = base64encode(tls_private_key.agent.private_key_pem)
  sensitive   = true
}
