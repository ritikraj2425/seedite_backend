#!/usr/bin/env bash
# One-time setup of an Ubuntu server for the Docker deploy. Safe to re-run: it never
# reinstalls or restarts Docker once it is there. Deploys never run it.
#
#   New EC2 server: paste this whole file as "User data" when launching (runs as root on first boot).
#   Existing server: scp deploy/setup-server.sh ubuntu@<host>:~ && ssh ubuntu@<host> 'sudo bash ~/setup-server.sh'
#
# It installs Docker, lets the deploy user run it, adds a swap file on small machines,
# creates ~/seedite, puts a time limit on Ubuntu's daily package-list refresh, and (only
# when nginx is not installed yet) sets up nginx in front of the app. It never changes an
# existing nginx, and never touches the firewall (use the cloud security group).
#
# TLS needs DNS to point at the server first, so it is one manual command afterwards:
#   sudo certbot --nginx -d api.seedite.in --redirect -m <your email> --agree-tos -n
set -euo pipefail

DEPLOY_USER="${DEPLOY_USER:-${SUDO_USER:-ubuntu}}"
DOMAIN="${SEEDITE_DOMAIN:-api.seedite.in}"
APP_PORT="${APP_PORT:-5000}"   # PORT in the production .env

if [[ $EUID -ne 0 ]]; then
  echo "Run with sudo." >&2
  exit 1
fi
id "$DEPLOY_USER" >/dev/null 2>&1 || { echo "User $DEPLOY_USER does not exist." >&2; exit 1; }

# Ubuntu's apt-daily.service only refreshes package lists. It has no time limit, so a hung
# download can hold the apt lock for months (Ubuntu bug LP #2003851; once 305 days on our
# server). Give it 30 min: a hang then ends by itself and updates carry on the next day.
echo "→ Limiting Ubuntu's daily package-list refresh to 30 min"
install -d /etc/systemd/system/apt-daily.service.d
cat > /etc/systemd/system/apt-daily.service.d/timeout.conf <<'CONF'
[Service]
TimeoutStartSec=30min
CONF
systemctl daemon-reload

pkgs=()
command -v docker >/dev/null 2>&1 || pkgs+=(docker.io curl)
fresh_nginx=0
if ! command -v nginx >/dev/null 2>&1; then
  fresh_nginx=1
  pkgs+=(nginx certbot python3-certbot-nginx)
fi

if (( ${#pkgs[@]} )); then
  echo "→ Installing: ${pkgs[*]}"
  export DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1  # no prompts, no service restarts
  # Stop a running list refresh (systemd ends its child processes too). apt-daily-upgrade,
  # which installs updates, is never stopped: interrupting dpkg can break packages.
  systemctl stop apt-daily.service 2>/dev/null || true
  # `apt-get update` does not wait for the lists lock (DPkg::Lock::Timeout doesn't cover it):
  # retry for up to 10 min while automatic updates finish.
  for i in $(seq 60); do
    if out=$(apt-get update -qq 2>&1); then break; fi
    if (( i == 60 )); then printf '%s\n' "$out" >&2; exit 1; fi
    if (( i == 1 )); then echo "  apt is busy (probably automatic updates); retrying for up to 10 min"; fi
    sleep 10
  done
  # Installing waits for the dpkg lock itself, up to 20 min (a long-unpatched server's
  # first automatic update run can take that long).
  apt-get -o DPkg::Lock::Timeout=1200 install -y -qq "${pkgs[@]}" >/dev/null
fi

# live-restore keeps containers running while the Docker daemon itself restarts (for example
# when unattended-upgrades patches it). Log limits are a default for any container.
# Written only if absent, so an existing daemon config is never overwritten.
systemctl enable --now docker >/dev/null
if [[ ! -f /etc/docker/daemon.json ]]; then
  install -d /etc/docker
  cat > /etc/docker/daemon.json <<'JSON'
{
  "live-restore": true,
  "log-driver": "json-file",
  "log-opts": { "max-size": "10m", "max-file": "3" }
}
JSON
  # Safe to reload here: with live-restore now on, running containers (if any) keep running.
  systemctl reload docker 2>/dev/null || systemctl restart docker
fi

# nginx on a new server: HTTP reverse proxy to the container (published on 127.0.0.1 by
# deploy.sh). Certbot adds TLS later and rewrites this file. Only when nginx was just
# installed: an existing server's nginx config is never touched.
if (( fresh_nginx )); then
  echo "→ Configuring nginx for $DOMAIN -> 127.0.0.1:$APP_PORT"
  cat > "/etc/nginx/sites-available/$DOMAIN" <<'NGINX'
server {
    listen 80;
    listen [::]:80;
    server_name @DOMAIN@;

    location / {
        proxy_pass http://127.0.0.1:@PORT@;
        proxy_http_version 1.1;

        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
}
NGINX
  sed -i "s/@DOMAIN@/$DOMAIN/; s/@PORT@/$APP_PORT/" "/etc/nginx/sites-available/$DOMAIN"
  ln -sf "/etc/nginx/sites-available/$DOMAIN" "/etc/nginx/sites-enabled/$DOMAIN"
  rm -f /etc/nginx/sites-enabled/default
  # nginx's default is 1 MB, too small for admin image/PDF uploads. Kept in its own file so
  # certbot's edits to the site file never affect it. (Videos go straight to Bunny.)
  echo 'client_max_body_size 25m;' > /etc/nginx/conf.d/upload-size.conf
  nginx -t
  systemctl enable --now nginx >/dev/null
  systemctl reload nginx
fi

echo "→ Allowing $DEPLOY_USER to run docker"
usermod -aG docker "$DEPLOY_USER"

# Small instances (1-2 GB) need swap to survive memory spikes and big uploads.
if [[ -z "$(swapon --show --noheadings)" ]]; then
  mem_mb=$(awk '/MemTotal/ {print int($2/1024)}' /proc/meminfo)
  if (( mem_mb < 4096 )); then
    echo "→ Adding a 2 GB swap file (RAM is ${mem_mb} MB)"
    fallocate -l 2G /swapfile
    chmod 600 /swapfile
    mkswap /swapfile >/dev/null
    swapon /swapfile
    grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
  fi
fi

home_dir=$(getent passwd "$DEPLOY_USER" | cut -d: -f6)
install -d -m 700 -o "$DEPLOY_USER" -g "$DEPLOY_USER" "$home_dir/seedite"

echo "✓ Done. $DEPLOY_USER needs a new SSH session for the docker group to apply."
docker --version
