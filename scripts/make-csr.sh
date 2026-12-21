#!/usr/bin/env bash
# HOST SIDE. Make the Roles Anywhere key and the CSR on the machine that will use
# it (jarvis-1, the bridge host). The key never leaves the host and never reaches
# Terraform, SSM or the repo (docs/adr/0008). The PC makes its own in the Windows
# store (docs/adr/0006), same CN rules.
#
# Usage: scripts/make-csr.sh <cn> [dir]     cn: jarvis-1 | jarvis-pcbridge | jarvis-agent | jarvis-drill
# Writes <dir>/<cn>.key (0600, ECDSA P-256) and <dir>/<cn>.csr. Send only the .csr out.
set -euo pipefail
cn=${1:-}; dir=${2:-.}
case "$cn" in jarvis-1|jarvis-pcbridge|jarvis-agent|jarvis-drill) ;; *) echo "usage: $0 <jarvis-1|jarvis-pcbridge|jarvis-agent|jarvis-drill> [dir]" >&2; exit 2 ;; esac
[ -d "$dir" ] || { echo "$dir: no such directory" >&2; exit 1; }
# The key must not live in a git work tree (repo or vault); same guard as sign-csr.sh.
dir_abs=$(cd "$dir" && pwd)
if git -C "$dir_abs" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  echo "$dir_abs is inside a git work tree: pick a directory outside the repo and the vault (e.g. /etc/jarvis/identity)" >&2; exit 1
fi
[ ! -e "$dir/$cn.key" ] || { echo "$dir/$cn.key exists: refusing to overwrite" >&2; exit 1; }
umask 077
openssl ecparam -name prime256v1 -genkey -noout -out "$dir/$cn.key"
openssl req -new -key "$dir/$cn.key" -sha256 -subj "/CN=$cn/O=jarvis" -out "$dir/$cn.csr"
echo "key: $dir/$cn.key (stays here). CSR to sign offline: $dir/$cn.csr"
