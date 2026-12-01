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
  keep_disk    = var.keep_disk
  image        = var.image
  location     = var.location
  ssh_keys     = [hcloud_ssh_key.admin.id] # also stops Hetzner from emailing a root password
  firewall_ids = [hcloud_firewall.deny_inbound.id]
  backups      = false # stateless: the vault is a git clone that lives on GitHub, secrets live in SSM
  labels       = var.labels

  public_net {
    ipv4_enabled = true # GitHub and GHCR have no IPv6, so IPv4 stays (+$0.60/mo)
    ipv6_enabled = true
  }

  # sensitive(): the rendered file carries the Roles Anywhere client key, so
  # plans show "(sensitive value)" instead of printing it to public CI logs.
  user_data = sensitive(templatefile("${path.module}/cloud-init.yaml.tftpl", {
    admin_user             = var.admin_user
    ssh_public_key         = var.ssh_public_key
    aws_region             = var.aws_region
    trust_anchor_arn       = var.rolesanywhere.trust_anchor_arn
    profile_arn            = var.rolesanywhere.profile_arn
    role_arn               = var.rolesanywhere.role_arn
    client_cert_pem        = var.rolesanywhere.client_cert_pem
    client_key_pem         = var.client_key_pem
    signing_helper_version = var.signing_helper.version
    signing_helper_sha256  = var.signing_helper.sha256
    ssm_prefix             = var.ssm_prefix
    app_repo               = var.app.repo
    app_branch             = var.app.branch
    app_dir                = var.app.dir
    compose_file           = var.app.compose_file
    watch_paths            = join(" ", var.app.watch_paths)
    app_uid                = var.app.uid
    app_gid                = var.app.gid
    files                  = { for f in fileset("${path.module}/files", "*") : f => file("${path.module}/files/${f}") }
  }))

  lifecycle {
    # cloud-init runs on first boot only. Without this, editing the template
    # would silently plan a destroy-and-recreate of the server. The server is
    # stateless, so rebuilding on purpose is safe: run the terraform workflow by
    # hand with replace_server, or locally
    #   terraform apply -replace=module.vps.hcloud_server.this
    # Secrets don't need a rebuild: they come from SSM at runtime.
    ignore_changes = [user_data, ssh_keys, image]
  }
}
