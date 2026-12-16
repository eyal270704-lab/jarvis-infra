#!/bin/bash
# Pull-based deploy, run by jarvis-deploy.timer every 2 minutes. Nothing ever
# connects to this server to deploy: it pulls from GitHub with its deploy key.
#
#   1. Clone jarvis-brain to APP_DIR once, as jarvis-app, over SSH with the deploy key.
#   2. Fast-forward to origin/APP_BRANCH when it can, under the app's own git lock
#      (scripts/git-lock.sh: mkdir .git/jarvis-git.lock), so it never races the
#      autosave container. Local commits or conflicting edits: left to autosave.
#   3. Refuse compose files that could escape the metadata guard or own the host.
#      A guard against mistakes in jarvis-brain, not a wall against a hostile main
#      (ADR 0003, accepted risks).
#   4. Render the compose file once into a root-only file, check that, and
#      docker compose up -d --build from it when the watched paths, the secrets or the
#      compose settings changed since the last successful deploy. A failed
#      deploy is retried when something changes, or after an hour. claude-rc (the live
#      Remote Control sessions) is left out of `up` unless what it runs from changed.
#   5. Say how it went in $APP_DIR/.jarvis/deploy.json ({result: ok|refused|failed,
#      message, sha, at}), so a refused or failed deploy shows in vps-status and on
#      the phone instead of "not present yet" (jarvis-brain scripts/vpsstatus.py).
set -uo pipefail

# shellcheck source=/dev/null
. /etc/jarvis/jarvis.conf
: "${APP_DIR:?}" "${APP_REPO:?}" "${APP_BRANCH:?}" "${COMPOSE_FILE:?}"
WATCH_PATHS="${WATCH_PATHS:-.}"

STATE=/var/lib/jarvis-deploy
KEY=/run/jarvis/secrets/deploy_key
COMPOSE_ENV=/etc/jarvis/compose.env
RENDER_DIR=/run/jarvis-deploy
RENDERED=$RENDER_DIR/compose.rendered.yaml # JSON, which is YAML
APP_USER=jarvis-app
HOLD=claude-rc # recreated only when its own inputs change: a restart kills live sessions

log() { echo "jarvis-deploy: $*"; }

as_app() {
  runuser -u "$APP_USER" -- env HOME=/var/lib/jarvis-app \
    GIT_SSH_COMMAND="ssh -i $KEY -o IdentitiesOnly=yes -o UserKnownHostsFile=/etc/jarvis/github_known_hosts -o StrictHostKeyChecking=yes -o BatchMode=yes" \
    "$@"
}

LOCK="$APP_DIR/.git/jarvis-git.lock"
take_git_lock() {
  local i
  for ((i = 0; i < 20; i++)); do
    if as_app mkdir "$LOCK" 2>/dev/null; then
      trap 'rmdir "$LOCK" 2>/dev/null' EXIT
      return 0
    fi
    # Same rule as the app: a lock older than two minutes was left by a killed run.
    [ -n "$(find "$LOCK" -maxdepth 0 -mmin +2 2>/dev/null)" ] && rmdir "$LOCK" 2>/dev/null
    sleep 1
  done
  return 1
}
release_git_lock() { rmdir "$LOCK" 2>/dev/null; trap - EXIT; }

sync_repo() {
  if [ ! -d "$APP_DIR/.git" ]; then
    log "cloning $APP_REPO ($APP_BRANCH) into $APP_DIR"
    install -d -o "$APP_USER" -g "$APP_USER" -m 0750 "$APP_DIR"
    as_app git clone -q --branch "$APP_BRANCH" "$APP_REPO" "$APP_DIR" || { log "clone failed"; return 1; }
    return 0
  fi
  take_git_lock || { log "git lock busy; next run"; return 0; }
  if ! as_app git -C "$APP_DIR" fetch -q origin "$APP_BRANCH"; then
    log "fetch failed (offline, or the deploy key isn't on the repo)"
    release_git_lock
    return 0
  fi
  local head remote
  head=$(as_app git -C "$APP_DIR" rev-parse HEAD)
  remote=$(as_app git -C "$APP_DIR" rev-parse "origin/$APP_BRANCH")
  if [ "$head" != "$remote" ]; then
    if as_app git -C "$APP_DIR" merge-base --is-ancestor HEAD "origin/$APP_BRANCH"; then
      as_app git -C "$APP_DIR" merge -q --ff-only "origin/$APP_BRANCH" \
        || log "fast-forward blocked by local edits; autosave reconciles them"
    else
      log "local commits not on origin yet; autosave pushes them"
    fi
  fi
  release_git_lock
}

# Record the outcome of a deploy for the app: $1 is ok, refused or failed; $2 a short
# reason. Written as the app user, atomically; never fails the deploy. The containers
# can write this file too, so it is a signal, not proof.
#   `sha` is the last commit that touched the deployed paths, not HEAD: HEAD moves with
#   every vault autosave, and the alert is keyed on sha + at.
#   `at` moves only when result, message or sha change, so the same refusal, retried
#   every hour, is one alert and not one an hour.
# Root never reads or writes the file itself (a container could swap it for a FIFO):
# every touch goes through as_app, with a timeout, on a name made by mktemp.
write_status() {
  local dir="$APP_DIR/.jarvis" msg sha head cur="" tmp
  # Only plain characters survive, so the JSON below needs no escaping.
  msg=$(tr -c 'A-Za-z0-9 .,:;_/()=-' ' ' <<<"${2:0:300}")
  # shellcheck disable=SC2086 # WATCH_PATHS is a space-separated list of paths
  sha=$(as_app git -C "$APP_DIR" log -1 --format=%h -- $WATCH_PATHS "$COMPOSE_FILE" 2>/dev/null) || sha=""
  head="{\"result\":\"$1\",\"message\":\"${msg%% }\",\"sha\":\"${sha:-?}\""
  [ -f "$dir/deploy.json" ] && cur=$(as_app timeout 2 head -c 2000 "$dir/deploy.json" 2>/dev/null)
  [[ "$cur" == "$head",* ]] && return 0
  as_app mkdir -p "$dir" || return 0
  tmp=$(as_app mktemp "$dir/.deploy.XXXXXX") || return 0
  if printf '%s,"at":"%s"}\n' "$head" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" | as_app tee "$tmp" >/dev/null \
    && as_app chmod 0644 "$tmp" && as_app mv -f "$tmp" "$dir/deploy.json"; then
    return 0
  fi
  as_app rm -f "$tmp"
  return 0
}

# Anything that would let a container reach the metadata service as root, or
# take over the host (and with it the Roles Anywhere key), is refused.
unsafe_settings() {
  jq -r '
    (.services // {}) | to_entries[] | .key as $s | .value |
    (if .privileged == true then "\($s): privileged" else empty end),
    (if (.network_mode // "") == "host" then "\($s): network_mode host" else empty end),
    (if (.pid // "") == "host" then "\($s): pid host" else empty end),
    (if (.ipc // "") == "host" then "\($s): ipc host" else empty end),
    (if (.userns_mode // "") == "host" then "\($s): userns_mode host" else empty end),
    ((.cap_add // [])[] | ascii_upcase | sub("^CAP_"; "")
      | select(IN("ALL", "SYS_ADMIN", "SYS_MODULE", "SYS_PTRACE", "SYS_RAWIO", "DAC_READ_SEARCH", "NET_ADMIN", "BPF"))
      | "\($s): cap_add \(.)"),
    ((.devices // [])[] | "\($s): device \(.source // .)")
  ' <<<"$1"
  # A named volume with driver_opts can be a bind (o: bind, device: /etc) in disguise.
  jq -r '
    (.volumes // {}) | to_entries[] | select((.value.driver_opts // {}) | length > 0)
    | "volume \(.key): driver_opts"
  ' <<<"$1"
}

# True if path $1 is root $2 or under it.
under() { [ "$1" = "$2" ] || [[ "$1" == "$2"/* ]]; }

# Host paths are an allowlist: bind mounts only from the checkout; secrets and
# configs files from the checkout or /run/jarvis/secrets. Paths are resolved
# with realpath (symlinks and ..), so a link in the repo pointing at /etc fails.
# A container could still swap a directory for a symlink after this check: it
# is a guard against mistakes, not a boundary.
unsafe_paths() {
  local app rec kind rest label src real
  app=$(realpath -m -- "$APP_DIR")
  while IFS= read -r -d '' rec; do
    kind=${rec%%$'\t'*}
    rest=${rec#*$'\t'}
    label=${rest%%$'\t'*}
    src=${rest#*$'\t'}
    if [[ "$src" != /* || "/$src/" == */../* ]]; then
      echo "$label: $src is not an absolute path without .."
      continue
    fi
    real=$(realpath -m -- "$src")
    under "$real" "$app" && continue
    if [ "$kind" = file ]; then
      under "$real" /run/jarvis/secrets && continue
      echo "$label: $src ($real) is outside $APP_DIR and /run/jarvis/secrets"
    else
      echo "$label: bind-mounts $src ($real), outside $APP_DIR"
    fi
  done < <(jq -j '
    ((.services // {}) | to_entries[] | .key as $s
      | (.value.volumes // [])[] | select(.type == "bind")
      | "bind\t\($s)\t\(.source)\u0000"),
    ((.secrets // {}) | to_entries[] | select(.value.file != null)
      | "file\tsecret \(.key)\t\(.value.file)\u0000"),
    ((.configs // {}) | to_entries[] | select(.value.file != null)
      | "file\tconfig \(.key)\t\(.value.file)\u0000")
  ' <<<"$1")
}

# Hash of what service $HOLD runs from, in rendered config $1: its settings (env values
# included), its networks and volumes, and the build of its image, whichever service
# builds it. The checkout itself is mounted, so a code change is not an input.
hold_fp() {
  local spec ctx file
  spec=$(jq -cS --arg s "$HOLD" '.services[$s] as $v
    | (($v.networks // {}) | keys) as $nets | [($v.volumes // [])[].source] as $vols
    | {v: $v,
       n: ((.networks // {}) | with_entries(select(.key | IN($nets[])))),
       d: ((.volumes // {}) | with_entries(select(.key | IN($vols[])))),
       b: [.services[] | select(.build and .image == $v.image) | .build]}' <<<"$1") || return 1
  {
    echo "$spec"
    while IFS=$'\t' read -r ctx file; do
      ctx=${ctx#"$APP_DIR"/}
      as_app git -C "$APP_DIR" ls-tree HEAD -- "$ctx/$file"
      # Files copied into the image count too.
      if as_app git -C "$APP_DIR" show "HEAD:$ctx/$file" | grep -iE '^[[:space:]]*(COPY|ADD)[[:space:]]' >/dev/null; then
        as_app git -C "$APP_DIR" ls-tree HEAD -- "$ctx"
      fi
    done < <(jq -r '.b[] | [.context, .dockerfile // "Dockerfile"] | @tsv' <<<"$spec")
  } | sha256sum | cut -d' ' -f1
}

deploy() {
  local file="$APP_DIR/$COMPOSE_FILE"
  if [ ! -f "$file" ]; then
    log "no $COMPOSE_FILE in jarvis-brain yet; nothing to run"
    return 0
  fi
  # The checkout is writable by the containers (uid 10001), so compose.yaml could
  # change between the check and `up`. So: render it once into a root-only file,
  # check what compose makes of that file, and run `up` from that same file.
  # The rendered file has absolute paths (build contexts, binds) and the env_file
  # values inlined, hence 0600 in a 0700 root directory on tmpfs.
  local -a source=(docker compose --project-name jarvis --file "$file" --env-file "$COMPOSE_ENV")
  local -a compose=(docker compose --project-name jarvis --file "$RENDERED"
    --project-directory "$(dirname "$file")" --env-file "$COMPOSE_ENV")

  local tree fp
  # shellcheck disable=SC2086 # WATCH_PATHS is a space-separated list of paths
  tree=$(as_app git -C "$APP_DIR" ls-tree HEAD -- $WATCH_PATHS "$COMPOSE_FILE" | sha256sum | cut -d' ' -f1)
  fp="$tree $(cat /run/jarvis/secrets.sha256 2>/dev/null) $(sha256sum <"$COMPOSE_ENV" | cut -d' ' -f1)"
  if [ "$fp" = "$(cat "$STATE/deployed" 2>/dev/null)" ]; then
    # Already running: also true after a fix by revert, so clear an old refusal. No
    # write when nothing changed.
    write_status ok ""
    return 0
  fi
  if [ "$fp" = "$(cat "$STATE/failed" 2>/dev/null)" ] && [ -z "$(find "$STATE/failed" -mmin +60 2>/dev/null)" ]; then
    return 0 # this exact input failed less than an hour ago; logged then
  fi

  local cfg bad err
  install -d -o root -g root -m 0700 "$RENDER_DIR"
  install -o root -g root -m 0600 /dev/null "$RENDERED"
  # stderr to $err, the rendered config to the file
  if ! err=$("${source[@]}" config --format json 2>&1 >"$RENDERED"); then
    log "compose config is invalid: $err"
    write_status failed "compose config is invalid: $err"
    echo "$fp" >"$STATE/failed"
    return 1
  fi
  # Read back the way `up` will read it: this, not the source, is what is checked.
  # stderr kept apart: a compose warning mixed into the JSON would make jq see
  # nothing, and the checks below would pass an unchecked file.
  if ! cfg=$("${compose[@]}" config --format json 2>"$RENDER_DIR/readback.err") \
    || ! jq -e 'type == "object"' >/dev/null 2>&1 <<<"$cfg"; then
    log "the rendered compose config doesn't read back as JSON: $(cat "$RENDER_DIR/readback.err")"
    write_status failed "the rendered compose config doesn't read back as JSON"
    echo "$fp" >"$STATE/failed"
    return 1
  fi
  bad=$(
    unsafe_settings "$cfg"
    unsafe_paths "$cfg"
  )
  if [ -n "$bad" ]; then
    log "refusing to deploy, unsafe settings:"
    while IFS= read -r line; do log "  $line"; done <<<"$bad"
    write_status refused "unsafe settings: $(tr '\n' ';' <<<"$bad")"
    echo "$fp" >"$STATE/failed"
    return 1
  fi

  # Every service, or every service but $HOLD when it runs and its inputs are the ones
  # it was started with. No record yet (first run of this version): keep it, record now.
  local hold="" was
  local -a only=()
  if jq -e --arg s "$HOLD" '.services | has($s)' >/dev/null <<<"$cfg" && hold=$(hold_fp "$cfg"); then
    was=$(cat "$STATE/hold" 2>/dev/null)
    if [ "${was:-$hold}" = "$hold" ] && [ -n "$(docker ps -q --filter status=running \
      --filter label=com.docker.compose.project=jarvis --filter "label=com.docker.compose.service=$HOLD")" ]; then
      mapfile -t only < <(jq -r --arg s "$HOLD" '.services | keys[] | select(. != $s)' <<<"$cfg")
      log "$HOLD is unchanged; leaving it running"
    else
      log "$HOLD is down or its inputs changed; it is started or recreated"
    fi
  fi

  log "deploying (${tree:0:12})"
  if "${compose[@]}" up -d --build --remove-orphans "${only[@]}"; then
    echo "$fp" >"$STATE/deployed"
    [ -z "$hold" ] || echo "$hold" >"$STATE/hold"
    rm -f "$STATE/failed"
    write_status ok ""
    log "deployed"
  else
    write_status failed "docker compose up failed"
    echo "$fp" >"$STATE/failed"
    log "deploy failed; retried on the next change, or in an hour"
    return 1
  fi
}

install -d -m 0700 "$STATE"
if [ ! -s "$KEY" ]; then
  log "no deploy key yet (SSM $SSM_PREFIX/host/deploy_key is still a placeholder?)"
  exit 0
fi
sync_repo || exit 1
deploy
