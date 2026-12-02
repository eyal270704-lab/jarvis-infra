output "tunnel_id" {
  value = cloudflare_zero_trust_tunnel_cloudflared.this.id
}

output "tunnel_token" {
  description = "Connector credential for cloudflared on the server."
  value       = local.tunnel_token
  sensitive   = true
}

output "app_url" {
  value = "https://${local.app_host}"
}

output "ssh_host" {
  value = local.ssh_host
}

output "ntfy_url" {
  value = "https://${local.ntfy_host}"
}

output "site_url" {
  value = "https://${local.site_host}"
}
