output "tunnel_id" {
  value = cloudflare_zero_trust_tunnel_cloudflared.this.id
}

output "tunnel_token" {
  description = "Connector credential for cloudflared on the server."
  value       = data.cloudflare_zero_trust_tunnel_cloudflared_token.this.token
  sensitive   = true
}

output "app_url" {
  value = "https://${local.app_host}"
}

output "ssh_host" {
  value = local.ssh_host
}
