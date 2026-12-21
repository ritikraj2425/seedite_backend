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
# A hung `apt-get update` can hold the apt lock for months (seen on the production server:
# 305 days). It only refreshes package lists, so stopping a stale one (older than
# STALE_APT_SECS, default 30 min) is safe. Installs/upgrades (dpkg) are never touched.
STALE_APT_SECS="${STALE_APT_SECS:-1800}"
for pid in $(pgrep -x apt-get || true); do
  args=$(ps -o args= -p "$pid" || true)
  age=$(ps -o etimes= -p "$pid" | tr -d ' ' || true)
  if [[ "$args" == *" update"* && "${age:-0}" -gt "$STALE_APT_SECS" ]]; then
    echo "  stale 'apt-get update' (pid $pid, running ${age}s) is blocking apt: stopping it"
    kill "$pid" || true
    sleep 3
    if kill -0 "$pid" 2>/dev/null; then kill -9 "$pid" || true; fi
  fi
done
# Ubuntu's automatic updates hold the apt lock while they run. On a server that has not been
# patched for months that first run can take 10-20 minutes: wait (max 20 min), saying so.
# `unattended-upgrade-shutdown` is a daemon that always runs and holds no lock, so match
# only real apt/dpkg work and the unattended-upgrade run itself.
apt_busy() {
  pgrep -x 'apt|apt-get|dpkg' >/dev/null ||
    pgrep -f '^/usr/bin/python3 /usr/bin/unattended-upgrade( |$)' >/dev/null
}
for i in $(seq 120); do
  apt_busy || break
  if (( i == 1 )); then
    echo "  apt is busy (probably automatic updates); waiting up to 20 min. Holder:"
    pgrep -af 'apt|dpkg|unattended-upgrade' | grep -v shutdown | sed 's/^/   /' || true
  elif (( i % 12 == 0 )); then
    echo "  still waiting for apt ($((i / 6)) min so far)..."
  fi
  sleep 10
done
apt-get -o DPkg::Lock::Timeout=120 update -qq
apt-get -o DPkg::Lock::Timeout=120 install -y -qq docker.io curl >/dev/null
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
