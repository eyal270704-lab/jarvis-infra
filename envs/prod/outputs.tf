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
