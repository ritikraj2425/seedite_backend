#!/usr/bin/env bash
# Runs ON the server as the deploy user (sent and invoked over SSH by .github/workflows/deploy.yml).
#
# Swaps the `seedite-api` container to $IMAGE, checks /api/health, and rolls back to the
# previous container + .env (or, on the very first run, to the old PM2 app) if the check fails.
#
# Inputs (environment):
#   IMAGE       required  ghcr.io/<owner>/<repo>:<40-char commit sha>
#   ENV_B64     required  base64 of the production .env (the PROD_ENV_FILE secret)
#   GHCR_USER   optional  registry login for private GHCR images. The workflow passes the
#   GHCR_TOKEN  optional  job's short-lived GITHUB_TOKEN; it is never written to the server's disk
#                         beyond a temp dir that is deleted on exit.
#   BIND_ADDR   optional  host address to publish on. Default: 127.0.0.1 when nginx/caddy runs, else 0.0.0.0
#   MEM_LIMIT   optional  container memory cap, e.g. 768m. Default: none
#
# Server layout (created on first run):
#   ~/seedite/.env         production env, mode 600, mounted read-only at /app/.env
#   ~/seedite/.env.prev    env of the previous deploy, restored on rollback
#   ~/seedite/uploads      persistent /app/uploads (legacy local video uploads)
#   ~/seedite/tmp          disk-backed /tmp (multer stages uploads of up to 1 GB here)
#   ~/seedite/deploys.log  one line per deploy attempt
set -euo pipefail

: "${IMAGE:?IMAGE is required}"
: "${ENV_B64:?ENV_B64 is required}"
[[ "$IMAGE" =~ ^[a-z0-9.:/_-]+:[0-9a-f]{40}$ ]] || { echo "ERROR: unexpected IMAGE '$IMAGE'" >&2; exit 1; }

readonly NAME="seedite-api"
readonly BASE="$HOME/seedite"
readonly LEGACY_DIR="$HOME/backend/seedite_backend"   # old git-pull + PM2 deploy
readonly LEGACY_PM2="Backendapi"
readonly MIN_FREE_MB=1500

log() { printf '→ %s\n' "$*"; }
err() { printf 'ERROR: %s\n' "$*" >&2; }
record() { printf '%s %s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$IMAGE" >> "$BASE/deploys.log"; }

if ! docker info >/dev/null 2>&1; then
  err "docker is not usable by $(whoami). Run deploy/setup-server.sh once, then start a new SSH session."
  exit 1
fi

install -d -m 700 "$BASE"
install -d "$BASE/uploads" "$BASE/tmp"

# One deploy at a time on this host.
exec 200>"$BASE/.deploy.lock"
flock -x 200

# Registry credentials live only in this temp dir, removed however the script exits.
DOCKER_AUTH_DIR=$(mktemp -d)
trap 'rm -rf "$DOCKER_AUTH_DIR"' EXIT

# ---------- preflight ----------
free_mb=$(df -Pm / | awk 'NR==2 {print $4}')
if (( free_mb < MIN_FREE_MB )); then
  docker image prune -f >/dev/null 2>&1 || true
  free_mb=$(df -Pm / | awk 'NR==2 {print $4}')
  if (( free_mb < MIN_FREE_MB )); then
    err "only ${free_mb} MB free on /, need ${MIN_FREE_MB} MB. Free up disk and re-run."
    exit 1
  fi
fi

# ---------- env file ----------
umask 077
[[ -f "$BASE/.env" ]] && cp -p "$BASE/.env" "$BASE/.env.prev"
printf '%s' "$ENV_B64" | base64 -d > "$BASE/.env.new"
mv "$BASE/.env.new" "$BASE/.env"
umask 022

env_port() { # PORT from an env file, default 5000
  local p
  p=$(grep -E '^[[:space:]]*PORT[[:space:]]*=' "$1" 2>/dev/null | tail -1 | cut -d= -f2- | tr -d "\"' \r" || true)
  echo "${p:-5000}"
}
PORT=$(env_port "$BASE/.env")

if [[ -z "${BIND_ADDR:-}" ]]; then
  if systemctl is-active --quiet nginx 2>/dev/null || systemctl is-active --quiet caddy 2>/dev/null; then
    BIND_ADDR="127.0.0.1"
  else
    BIND_ADDR="0.0.0.0"
    echo "WARN: no nginx/caddy found; publishing on 0.0.0.0:$PORT (same exposure as the old PM2 app)."
  fi
fi
case "$BIND_ADDR" in
  0.0.0.0|127.0.0.1) HEALTH_HOST="127.0.0.1" ;;
  *) HEALTH_HOST="$BIND_ADDR" ;;
esac

# ---------- first run: carry over legacy local uploads ----------
if [[ -d "$LEGACY_DIR/uploads" && ! -e "$BASE/uploads/.migrated" ]]; then
  # Hard links (same disk): no extra space and instant, even for large video folders.
  log "Linking legacy uploads from $LEGACY_DIR/uploads (no overwrite)"
  cp -anl "$LEGACY_DIR/uploads/." "$BASE/uploads/"
  touch "$BASE/uploads/.migrated"
fi
# Remove abandoned temp upload files (older than 2h).
find "$BASE/tmp" -mindepth 1 -mmin +120 -delete 2>/dev/null || true

# ---------- helpers ----------
run_container() { # $1 image, $2 env file
  local port mem_args=()
  port=$(env_port "$2")
  [[ -n "${MEM_LIMIT:-}" ]] && mem_args=(--memory "$MEM_LIMIT")
  docker run -d \
    --name "$NAME" \
    --restart unless-stopped \
    --user "$(id -u):$(id -g)" \
    -e NODE_ENV=production \
    -v "$2:/app/.env:ro" \
    -v "$BASE/uploads:/app/uploads" \
    -v "$BASE/tmp:/tmp" \
    -p "$BIND_ADDR:$port:$port" \
    --read-only \
    --cap-drop ALL \
    --security-opt no-new-privileges \
    --pids-limit 512 \
    "${mem_args[@]}" \
    --stop-timeout 20 \
    --log-opt max-size=10m --log-opt max-file=3 \
    "$1" >/dev/null
}

wait_healthy() { # $1 port. Healthy = API answers AND MongoDB is connected.
  local body restarts
  for _ in $(seq 1 40); do
    body=$(curl -fsS --max-time 3 "http://$HEALTH_HOST:$1/api/health" 2>/dev/null || true)
    [[ "$body" == *'"db":"connected"'* ]] && return 0
    # Crash-looping (the app exits on startup errors): give up now instead of after 80s.
    restarts=$(docker inspect -f '{{.RestartCount}}' "$NAME" 2>/dev/null || echo 0)
    (( restarts >= 2 )) && return 1
    sleep 2
  done
  return 1
}

load_pm2() {
  command -v pm2 >/dev/null 2>&1 && return 0
  # shellcheck disable=SC1091
  [[ -s "$HOME/.nvm/nvm.sh" ]] && source "$HOME/.nvm/nvm.sh" >/dev/null 2>&1
  command -v pm2 >/dev/null 2>&1
}

legacy_pm2_present() {
  local list
  list=$(pm2 jlist 2>/dev/null || true)
  grep -q "\"name\":\"$LEGACY_PM2\"" <<<"$list"
}

# ---------- pull ----------
if [[ -n "${GHCR_TOKEN:-}" ]]; then
  printf '%s' "$GHCR_TOKEN" \
    | docker --config "$DOCKER_AUTH_DIR" login ghcr.io -u "${GHCR_USER:-github}" --password-stdin >/dev/null
fi
log "Pulling $IMAGE"
docker --config "$DOCKER_AUTH_DIR" pull -q "$IMAGE" >/dev/null

# ---------- swap ----------
PREV_IMAGE=$(docker inspect --format='{{.Config.Image}}' "$NAME" 2>/dev/null || true)

PM2_WAS_RUNNING=0
if [[ -z "$PREV_IMAGE" ]] && load_pm2 && legacy_pm2_present; then
  PM2_WAS_RUNNING=1
fi

if [[ -n "$PREV_IMAGE" ]]; then
  log "Stopping current container ($PREV_IMAGE)"
  docker stop -t 20 "$NAME" >/dev/null 2>&1 || true
fi
docker rm -f "$NAME" >/dev/null 2>&1 || true
if (( PM2_WAS_RUNNING )); then
  log "First Docker deploy: stopping PM2 app '$LEGACY_PM2'"
  pm2 stop "$LEGACY_PM2" >/dev/null
fi

log "Starting $IMAGE on $BIND_ADDR:$PORT"
# A failed `docker run` (for example the port is still taken) takes the rollback path too.
if ! run_container "$IMAGE" "$BASE/.env" || ! wait_healthy "$PORT"; then
  err "new container did not start or failed /api/health. Last logs:"
  docker logs --tail 60 "$NAME" >&2 || true
  docker rm -f "$NAME" >/dev/null 2>&1 || true

  if [[ -n "$PREV_IMAGE" ]]; then
    log "Rolling back to $PREV_IMAGE" >&2
    [[ -f "$BASE/.env.prev" ]] && cp -p "$BASE/.env.prev" "$BASE/.env"
    if run_container "$PREV_IMAGE" "$BASE/.env" && wait_healthy "$(env_port "$BASE/.env")"; then
      echo "✓ Rollback healthy; the previous version is serving." >&2
    else
      err "CRITICAL: rollback is unhealthy too. Check 'docker logs $NAME'."
    fi
    [[ "$PREV_IMAGE" != "$IMAGE" ]] && docker rmi "$IMAGE" >/dev/null 2>&1 || true
  elif (( PM2_WAS_RUNNING )); then
    log "Restoring PM2 app '$LEGACY_PM2'" >&2
    pm2 start "$LEGACY_PM2" >/dev/null && echo "✓ PM2 app restored." >&2
  fi
  record "FAILED"
  exit 1
fi

if (( PM2_WAS_RUNNING )); then
  # Docker now owns the app; remove it from PM2 so a reboot can't start both.
  pm2 delete "$LEGACY_PM2" >/dev/null && pm2 save >/dev/null || true
  log "Removed '$LEGACY_PM2' from PM2 (old code stays in $LEGACY_DIR; delete it once you're happy)."
fi

# ---------- cleanup: keep the new image and the previous one (for rollback) ----------
REPO="${IMAGE%:*}"
docker images --format '{{.Repository}}:{{.Tag}}' \
  | grep "^${REPO}:" \
  | grep -vxF -e "$IMAGE" -e "${PREV_IMAGE:-__none__}" \
  | xargs -r docker rmi >/dev/null 2>&1 || true
docker image prune -f >/dev/null 2>&1 || true

record "OK"
echo "✓ Deployed $IMAGE (disk free: $(df -h / | awk 'NR==2 {print $4 " of " $2}'))"
