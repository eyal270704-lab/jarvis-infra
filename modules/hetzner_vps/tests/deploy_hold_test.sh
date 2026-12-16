#!/bin/bash
# Test for deploy() in files/jarvis-deploy.sh: claude-rc keeps running through a deploy
# that doesn't change what it runs from, and is recreated by one that does. Runs the real
# functions against real docker, so it needs root and a machine with no `jarvis` compose
# project of its own: CI, never the server.
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
if [ -n "$(docker ps -aq --filter label=com.docker.compose.project=jarvis)" ]; then
  echo "this machine already runs a jarvis compose project; not touching it" >&2
  exit 1
fi
tmp=$(mktemp -d)
# shellcheck disable=SC2329 # called by the trap
cleanup() {
  docker ps -aq --filter label=com.docker.compose.project=jarvis | xargs -r docker rm -f >/dev/null
  docker network rm jarvis_default >/dev/null 2>&1
  rm -rf "$tmp"
}
trap cleanup EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid

# shellcheck disable=SC2034 # read by the functions under test
APP_DIR="$tmp/app" WATCH_PATHS="deploy scripts" COMPOSE_FILE="deploy/compose.yaml" HOLD=claude-rc \
  STATE="$tmp/state" COMPOSE_ENV="$tmp/compose.env" RENDER_DIR="$tmp/render" RENDERED="$tmp/render/compose.json"
# The functions only: everything from log() to the main part, after our own settings.
eval "$(sed -n '/^log() {/,/^install -d -m 0700/p' "$here/../files/jarvis-deploy.sh" | sed '$d')"
# shellcheck disable=SC2329 # called by the functions under test
as_app() { "$@"; }
mkdir -p "$APP_DIR/deploy/claude" "$APP_DIR/scripts" "$STATE"
echo "RC_SWITCH=1" >"$COMPOSE_ENV"
git -C "$APP_DIR" init -q

# RUN date: a rebuild without the cache gives a new image id.
printf 'FROM busybox:1.36\nRUN date +%%s%%N >/built\n' >"$APP_DIR/deploy/claude/Dockerfile"
compose() { # compose <extra service line>
  cat >"$APP_DIR/deploy/compose.yaml" <<YAML
services:
  claude-rc:
    image: jarvis-hold-test:local
    pull_policy: never
    command: [sleep, "900"]
    stop_grace_period: 0s
    environment: {RC_SWITCH: "\${RC_SWITCH}"}
    volumes: ["..:/srv"]
  claude-jobs:
    image: jarvis-hold-test:local
    build: {context: ./claude}
    command: [sleep, "900"]
    stop_grace_period: 0s
$1
YAML
}
compose "  old: {image: 'busybox:1.36', command: [sleep, '900'], stop_grace_period: 0s}"

fail=0
check() { # check <name> <command...>
  local name=$1
  shift
  if "$@"; then echo "ok   $name"; else
    echo "FAIL $name"
    fail=1
  fi
}
id() { docker ps -q --no-trunc --filter status=running --filter label=com.docker.compose.project=jarvis --filter "label=com.docker.compose.service=$1"; }
# shellcheck disable=SC2329 # called through check
replaced() { [ -n "$(id "$1")" ] && [ "$(id "$1")" != "$2" ]; } # replaced <service> <old id>
roll() { # commit the checkout and deploy it
  date +%s%N >"$APP_DIR/scripts/tick"
  git -C "$APP_DIR" add -A && git -C "$APP_DIR" commit -q -m x
  deploy || {
    echo "FAIL deploy"
    fail=1
  }
}

roll
rc=$(id claude-rc)
jobs=$(id claude-jobs)
check "the first deploy starts claude-rc" test -n "$rc"
check "and the other services" test -n "$(id old)"

roll
check "a scripts/ change leaves claude-rc running" test "$(id claude-rc)" = "$rc"

docker builder prune -af >/dev/null
echo "a note" >"$APP_DIR/deploy/claude/jobs.sh"
compose ""
roll
check "a rebuilt image recreates claude-jobs" replaced claude-jobs "$jobs"
check "and leaves claude-rc running" test "$(id claude-rc)" = "$rc"
check "a service dropped from compose is still removed" test -z "$(id old)"

rm "$STATE/hold"
roll
check "no record yet: claude-rc is kept" test "$(id claude-rc)" = "$rc"
check "and its inputs are recorded" test -s "$STATE/hold"

echo "RC_SWITCH=0" >"$COMPOSE_ENV"
roll
check "an env change recreates claude-rc" replaced claude-rc "$rc"
rc=$(id claude-rc)

echo "RUN true" >>"$APP_DIR/deploy/claude/Dockerfile"
roll
check "a Dockerfile change recreates claude-rc" replaced claude-rc "$rc"

docker stop -t 0 "$(id claude-rc)" >/dev/null
roll
check "a stopped claude-rc is started again" test -n "$(id claude-rc)"

exit "$fail"
