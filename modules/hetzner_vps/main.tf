# One Hetzner server with no inbound ports at all. Traffic reaches it only
# through the outbound Cloudflare Tunnel that cloudflared opens at boot.

resource "hcloud_ssh_key" "admin" {
  name       = "${var.name}-admin"
  public_key = var.ssh_public_key
  labels     = var.labels
}

# A Hetzner firewall with no inbound rules drops all inbound traffic.
# With no outbound rules, all outbound traffic is allowed (cloudflared needs
# 7844/udp+tcp to Cloudflare, apt and git need 443).
resource "hcloud_firewall" "deny_inbound" {
  name   = "${var.name}-deny-inbound"
  labels = var.labels
}

resource "hcloud_server" "this" {
  name         = var.name
  server_type  = var.server_type
  image        = var.image
  location     = var.location
  ssh_keys     = [hcloud_ssh_key.admin.id] # also stops Hetzner from emailing a root password
  firewall_ids = [hcloud_firewall.deny_inbound.id]
  backups      = false # stateless in M1; the vault is a git clone and lives on GitHub
  labels       = var.labels

  public_net {
    ipv4_enabled = true # GitHub and GHCR have no IPv6, so IPv4 stays (+$0.60/mo)
    ipv6_enabled = true
  }

  # sensitive(): the rendered file carries the tunnel token, so plans show
  # "(sensitive value)" instead of printing it to public CI logs.
  user_data = sensitive(templatefile("${path.module}/cloud-init.yaml.tftpl", {
    admin_user     = var.admin_user
    ssh_public_key = var.ssh_public_key
    tunnel_token   = var.tunnel_token
  }))

  lifecycle {
    # cloud-init runs on first boot only. Without this, editing the template or
    # rotating the token would silently plan a destroy-and-recreate of the server.
    # To re-run it on purpose: terraform apply -replace=module.vps.hcloud_server.this
    ignore_changes = [user_data, ssh_keys, image]
  }
}
