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

output "watchdog_client_id" {
  description = "Access service token id (CF-Access-Client-Id) of the watchdog prober."
  value       = cloudflare_zero_trust_access_service_token.watchdog.client_id
  sensitive   = true
}

output "watchdog_client_secret" {
  description = "Access service token secret (CF-Access-Client-Secret) of the watchdog prober."
  value       = cloudflare_zero_trust_access_service_token.watchdog.client_secret
  sensitive   = true
}

output "brain_client_id" {
  description = "Access service token id for the brain hostname."
  value       = cloudflare_zero_trust_access_service_token.brain.client_id
  sensitive   = true
}

output "brain_client_secret" {
  description = "Access service token secret for the brain hostname."
  value       = cloudflare_zero_trust_access_service_token.brain.client_secret
  sensitive   = true
}
