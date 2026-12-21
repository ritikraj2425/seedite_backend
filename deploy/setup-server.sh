#!/usr/bin/env bash
# One-time setup of an Ubuntu server for the Docker deploy (safe to re-run).
# Use it on the current server before the first Docker deploy, and on any new server
# (for example after moving AWS accounts) before pointing SERVER_HOST at it.
#
#   scp deploy/setup-server.sh ubuntu@<host>:~ && ssh ubuntu@<host> 'sudo bash ~/setup-server.sh'
#
# It installs Docker, lets the deploy user run it, adds a swap file on small machines and
# creates ~/seedite. It does not touch nginx/TLS, the firewall or the running PM2 app.
set -euo pipefail

DEPLOY_USER="${DEPLOY_USER:-${SUDO_USER:-ubuntu}}"

if [[ $EUID -ne 0 ]]; then
  echo "Run with sudo." >&2
  exit 1
fi
id "$DEPLOY_USER" >/dev/null 2>&1 || { echo "User $DEPLOY_USER does not exist." >&2; exit 1; }

echo "→ Installing Docker (Ubuntu package) and curl"
export DEBIAN_FRONTEND=noninteractive NEEDRESTART_SUSPEND=1  # no prompts, no service restarts
# Ubuntu's automatic updates can hold the apt lock for several minutes: wait (max 10 min).
for i in $(seq 60); do
  pgrep -x 'apt|apt-get|dpkg|unattended-upgr' >/dev/null || break
  if (( i == 1 )); then
    echo "  apt is busy (probably automatic updates); waiting up to 10 min. Holder:"
    ps -o pid,etime,args -C apt,apt-get,dpkg,unattended-upgr | sed 's/^/    /'
  fi
  sleep 10
done
apt-get -o DPkg::Lock::Timeout=600 update -qq
apt-get -o DPkg::Lock::Timeout=600 install -y -qq docker.io curl >/dev/null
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

echo "✓ Done. $DEPLOY_USER must log out and back in (new SSH session) for the docker group to apply."
docker --version
