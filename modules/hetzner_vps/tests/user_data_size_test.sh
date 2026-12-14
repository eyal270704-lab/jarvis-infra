#!/bin/bash
# Hetzner refuses user_data over 32 KiB, and the error only shows when the server is
# (re)built. Render cloud-init.yaml.tftpl with stand-ins the size of a real RSA
# certificate and key, and fail with room to spare. Needs terraform; no cloud access.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
limit=${USER_DATA_LIMIT:-31744} # 32 KiB minus 1 KiB for a bigger cert or key
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat >"$tmp/main.tf" <<'TF'
variable "mod" { type = string }
locals {
  out = templatefile("${var.mod}/cloud-init.yaml.tftpl", {
    admin_user             = "admin"
    ssh_public_key         = format("ssh-ed25519 %80s admin@laptop", "")
    aws_region             = "eu-central-1"
    trust_anchor_arn       = format("arn:aws:rolesanywhere:eu-central-1:123456789012:trust-anchor/%36s", "")
    profile_arn            = format("arn:aws:rolesanywhere:eu-central-1:123456789012:profile/%36s", "")
    role_arn               = "arn:aws:iam::123456789012:role/jarvis-infra-jarvis-vps"
    client_cert_pem        = format("%1400s", "")
    client_key_pem         = format("%1700s", "")
    signing_helper_version = "1.7.1"
    signing_helper_sha256  = format("%64s", "")
    ssm_prefix             = "/jarvis"
    app_repo               = "git@github.com:example/jarvis-brain.git"
    app_branch             = "main"
    app_dir                = "/srv/jarvis-brain"
    compose_file           = "deploy/compose.yaml"
    watch_paths            = "deploy dashboard scripts"
    app_uid                = 10001
    app_gid                = 10001
    files                  = { for f in fileset("${var.mod}/files", "*") : f => file("${var.mod}/files/${f}") }
  })
}
TF
export CHECKPOINT_DISABLE=1
terraform -chdir="$tmp" init -input=false -backend=false >/dev/null
size=$(echo 'length(local.out)' | terraform -chdir="$tmp" console -var "mod=$here")
echo "user_data: $size bytes (limit for this check: $limit; Hetzner: 32768)"
[ "$size" -le "$limit" ]
