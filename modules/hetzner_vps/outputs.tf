output "server_id" {
  value = hcloud_server.this.id
}

output "ipv4" {
  description = "Nothing points at this address: the tunnel is outbound. Shown for debugging only."
  value       = hcloud_server.this.ipv4_address
}
