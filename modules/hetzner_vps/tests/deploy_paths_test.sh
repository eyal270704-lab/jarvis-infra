#!/bin/bash
# Test for unsafe_paths in files/jarvis-deploy.sh: which host paths a compose file may mount. Runs the real functions
# (cut out of the script) on hand-written rendered configs. Needs jq and realpath; no root, no docker.
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
script="$here/../files/jarvis-deploy.sh"
tmp=$(realpath "$(mktemp -d)")
trap 'rm -f "$tmp/volume"; rmdir "$tmp/app" "$tmp/elsewhere" "$tmp"' EXIT

fail=0
check() { # check <name> <command...>
  local name=$1
  shift
  if "$@"; then echo "ok   $name"; else echo "FAIL $name"; fail=1; fi
}
# shellcheck disable=SC2329 # the three below are called through check
bind() { printf '{"services":{"%s":{"volumes":[{"type":"bind","source":"%s"}]}}}' "$1" "$2"; }
# shellcheck disable=SC2329
allowed() { [ -z "$(unsafe_paths "$(bind "$1" "$2")")" ]; }
# shellcheck disable=SC2329
refused() { [ -n "$(unsafe_paths "$(bind "$1" "$2")")" ]; }

APP_DIR="$tmp/app"
BRAIN_DB_DIR="$tmp/volume"
# the real functions, with the volume's fixed path moved into the temp folder so that no root is needed
check "the script names the volume's folder" grep -q '"postgres /mnt/jarvis-brain-db"' "$script"
eval "$(sed -n '/^under() /p;/^unsafe_paths() {/,/^}/p' "$script" | sed "s#/mnt/jarvis-brain-db#$BRAIN_DB_DIR#")"
mkdir -p "$APP_DIR" "$BRAIN_DB_DIR" "$tmp/elsewhere"

check "the checkout is allowed" allowed dashboard "$APP_DIR/deploy"
check "postgres may mount the volume" allowed postgres "$BRAIN_DB_DIR"
check "another service may not" refused dashboard "$BRAIN_DB_DIR"
check "a folder under the volume is refused" refused postgres "$BRAIN_DB_DIR/pgdata"
check "the volume's parent is refused" refused postgres "$tmp"
check "a path with .. is refused" refused postgres "$BRAIN_DB_DIR/../elsewhere"
check "a secret file on the volume is refused" test -n \
  "$(unsafe_paths "{\"secrets\":{\"postgres\":{\"file\":\"$BRAIN_DB_DIR\"}}}")"
rmdir "$BRAIN_DB_DIR"
check "a volume that is not there yet is still allowed (the container refuses to start)" allowed postgres "$BRAIN_DB_DIR"
ln -s "$tmp/elsewhere" "$BRAIN_DB_DIR"
check "a symlink out of the volume's path is refused" refused postgres "$BRAIN_DB_DIR"

exit "$fail"
