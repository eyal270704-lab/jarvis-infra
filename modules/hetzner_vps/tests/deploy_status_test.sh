#!/bin/bash
# Test for write_status in files/jarvis-deploy.sh: the outcome file that
# jarvis-brain's scripts/vpsstatus.py reads (.jarvis/deploy.json). Runs the real
# function (cut out of the script) against a temp git repo that is shaped like the
# checkout: deploy/ is deployed, everything else (the vault) moves all the time.
# No root, no docker.
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
script="$here/../files/jarvis-deploy.sh"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
APP_DIR="$tmp/app"
WATCH_PATHS="deploy dashboard scripts"
COMPOSE_FILE="deploy/compose.yaml"
out="$APP_DIR/.jarvis/deploy.json"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid

# The function under test. as_app runs as the app user on the server; here it runs
# the command as is.
eval "$(sed -n '/^write_status() {/,/^}/p' "$script")"
# shellcheck disable=SC2329 # called by write_status
as_app() { "$@"; }

fail=0
check() { # check <name> <command...>
  local name=$1
  shift
  if "$@"; then echo "ok   $name"; else echo "FAIL $name"; fail=1; fi
}
PY=python3
"$PY" -c pass 2>/dev/null || PY=python
field() { "$PY" -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$out" "$1"; }
commit() { # commit <file>: change a file and commit it
  mkdir -p "$APP_DIR/$(dirname "$1")"
  date +%s%N >"$APP_DIR/$1"
  git -C "$APP_DIR" add -A -- "$1"
  git -C "$APP_DIR" commit -q -m "$1"
}

mkdir -p "$APP_DIR"
git -C "$APP_DIR" init -q
commit deploy/compose.yaml
commit vault/note.md

write_status refused "unsafe settings: pcbridge: privileged;"
check "refused is written as JSON" test "$(field result)" = refused
check "message is kept" test "$(field message)" = "unsafe settings: pcbridge: privileged;"
deploy_sha=$(git -C "$APP_DIR" log -1 --format=%h -- deploy)
check "sha is the last commit that touched deploy/" test "$(field sha)" = "$deploy_sha"
check "at is an ISO time" grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$' <<<"$(field at)"

# The case that matters: the vault is autosaved all day, HEAD moves, the deployed
# paths do not. The same refusal, retried an hour later, must keep its time (the
# phone alert is keyed on sha + at).
first=$(cat "$out")
sleep 1
commit vault/another-note.md
write_status refused "unsafe settings: pcbridge: privileged;"
check "a vault commit does not make the same refusal a new one" test "$(cat "$out")" = "$first"

commit deploy/compose.yaml
write_status refused "unsafe settings: pcbridge: privileged;"
check "a new deploy commit does" test "$(field sha)" != "$deploy_sha"

write_status failed "docker compose up failed"
check "a new outcome is rewritten" test "$(field result)" = failed

# shellcheck disable=SC2016 # the dollar sign is the point
write_status failed 'quote " backslash \ and $(subshell) in the message'
check "odd characters still give valid JSON" test "$(field result)" = failed

write_status ok ""
check "ok clears the problem" test "$(field result)" = ok
check "ok has no message" test "$(field message)" = ""

# A container could swap the file for a FIFO: root must not hang on it.
if command -v mkfifo >/dev/null; then
  rm -f "$out"
  mkfifo "$out"
  check "a FIFO in place of deploy.json does not hang the deploy" timeout 20 bash -c "$(declare -f write_status as_app); APP_DIR='$APP_DIR' WATCH_PATHS='$WATCH_PATHS' COMPOSE_FILE='$COMPOSE_FILE'; write_status failed x"
  check "and it is replaced by a regular file" test -f "$out"
fi

check "no temp file is left behind" test -z "$(find "$APP_DIR/.jarvis" -name '.deploy.*' 2>/dev/null)"

exit "$fail"
