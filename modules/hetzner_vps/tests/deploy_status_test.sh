#!/bin/bash
# Test for write_status in files/jarvis-deploy.sh: the outcome file that
# jarvis-brain's scripts/vpsstatus.py reads (.jarvis/deploy.json). Runs the real
# function (cut out of the script) against a temp dir; no root, no docker, no git.
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
script="$here/../files/jarvis-deploy.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
APP_DIR="$tmp/app"
out="$APP_DIR/.jarvis/deploy.json"

# The function under test, and the one helper it needs: as_app runs as the app user
# on the server; here it just runs the command, and answers for git.
eval "$(sed -n '/^write_status() {/,/^}/p' "$script")"
# shellcheck disable=SC2329 # called by write_status
as_app() { if [ "$1" = git ]; then echo abc123def456; else "$@"; fi; }

fail=0
check() { # check <name> <command...>
  local name=$1
  shift
  if "$@"; then echo "ok   $name"; else echo "FAIL $name"; fail=1; fi
}
PY=python3
"$PY" -c pass 2>/dev/null || PY=python
field() { "$PY" -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$out" "$1"; }

mkdir -p "$APP_DIR"

write_status refused "unsafe settings: pcbridge: privileged;"
check "refused is written as JSON" test "$(field result)" = refused
check "message and sha are kept" test "$(field message)" = "unsafe settings: pcbridge: privileged;" -a "$(field sha)" = abc123def456
check "at is an ISO time" grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$' <<<"$(field at)"

first=$(cat "$out")
sleep 1
write_status refused "unsafe settings: pcbridge: privileged;"
check "the same outcome keeps its time (one alert, not one an hour)" test "$(cat "$out")" = "$first"

write_status failed "docker compose up failed"
check "a new outcome is rewritten" test "$(field result)" = failed

# shellcheck disable=SC2016 # the dollar sign is the point
write_status failed 'quote " backslash \ and $(subshell) in the message'
check "odd characters still give valid JSON" test "$(field result)" = failed

write_status ok ""
check "ok clears the problem" test "$(field result)" = ok -a "$(field message)" = ""
check "no temp file is left behind" test ! -e "$APP_DIR/.jarvis/.deploy.json.tmp"

exit "$fail"
