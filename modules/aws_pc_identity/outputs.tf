output "pc_role_arn" {
  value = aws_iam_role.pc.arn
}

output "pc_profile_arn" {
  value = aws_rolesanywhere_profile.pc.arn
}

output "pc_client_cert_pem" {
  description = "Public. The PC's certificate, signed from pc_csr_pem; null until a CSR is given. The PC binds it to its own key with certreq -accept."
  value       = one(tls_locally_signed_cert.pc[*].cert_pem)
}

output "bridge_role_arn" {
  value = aws_iam_role.bridge.arn
}

output "bridge_profile_arn" {
  value = aws_rolesanywhere_profile.bridge.arn
}

output "bridge_cert_b64" {
  description = "The bridge's certificate, PEM base64-encoded on one line (SSM env value). Public, but handled like the key."
  value       = base64encode(tls_locally_signed_cert.bridge.cert_pem)
  sensitive   = true
}

output "bridge_key_b64" {
  description = "The bridge's private key, PEM base64-encoded on one line. Goes to SSM only."
  value       = base64encode(tls_private_key.bridge.private_key_pem)
  sensitive   = true
}

output "pc_role_name" {
  value = aws_iam_role.pc.name
}
