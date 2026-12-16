#!/bin/bash
# jarvis-deploy.sh must export BUILDX_NO_DEFAULT_ATTESTATIONS=1 before `compose up --build`.
# Without it the containerd image store tags each build with a new index digest (an
# attestation manifest differs per build), and compose recreates claude-rc on every deploy.
set -uo pipefail
f="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/../files/jarvis-deploy.sh"
exp=$(grep -n '^  export BUILDX_NO_DEFAULT_ATTESTATIONS=1$' "$f" | head -1 | cut -d: -f1)
# shellcheck disable=SC2016  # literal match, the single quotes are intentional
up=$(grep -n '"\${compose\[@\]}" up -d --build' "$f" | head -1 | cut -d: -f1)
if [ -z "$exp" ] || [ -z "$up" ] || [ "$exp" -ge "$up" ]; then
  echo "FAIL: BUILDX_NO_DEFAULT_ATTESTATIONS=1 is not exported before compose up --build" >&2
  exit 1
fi
echo "ok: attestations off before the build (line $exp, up at $up)"
