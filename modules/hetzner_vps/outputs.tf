output "server_id" {
  value = hcloud_server.this.id
}

output "ipv4" {
  description = "Nothing points at this address: the tunnel is outbound. Shown for debugging only."
  value       = hcloud_server.this.ipv4_address
}

output "ipv6_network" {
  value = hcloud_server.this.ipv6_network
}

output "source_cidrs" {
  description = "Where the server's traffic to AWS comes from (its IPv4 and IPv6 /64)."
  value       = ["${hcloud_server.this.ipv4_address}/32", hcloud_server.this.ipv6_network]
}
