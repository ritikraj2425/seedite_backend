# Deploying the Seedite API

Production runs as one Docker container (`seedite-api`) on a single Ubuntu server.
GitHub Actions builds, tests and publishes the image; the server only pulls and runs it.

```
PR / push   → build image → smoke test (boots against MongoDB) → vulnerability scan
push → main → publish ghcr.io/<owner>/seedite_backend:<commit sha> → SSH → deploy.sh
deploy.sh   → write .env → pull → swap container → /api/health → auto-rollback on failure
```

Workflow: [`.github/workflows/deploy.yml`](../.github/workflows/deploy.yml).

## Repository settings

Deploys run only from `main`, in the `production` environment. The four secrets can be
repository secrets or, better, `production` environment secrets (Settings → Environments →
production, with a deployment branch rule for `main` only), so no other branch can read them.

| Kind | Name | Value |
|---|---|---|
| Secret | `SERVER_HOST` | Server IP or hostname |
| Secret | `SERVER_SSH_KEY` | Private key for the deploy user |
| Secret | `SERVER_KNOWN_HOSTS` | The server's SSH host keys, see below |
| Secret | `PROD_ENV_FILE` | Full production `.env` (plain text, quotes are fine) |
| Variable (optional) | `SERVER_USER` | Deploy user, default `ubuntu` |
| Variable (optional) | `SERVER_PORT` | SSH port, default `22` |
| Variable (optional) | `BIND_ADDR` | Default: `127.0.0.1` behind nginx/caddy, else `0.0.0.0` |
| Variable (optional) | `MEM_LIMIT` | Container memory cap, e.g. `768m` |

`SERVER_KNOWN_HOSTS` lets the deploy refuse a spoofed server. Either paste the lines between
`-----BEGIN SSH HOST KEY KEYS-----` and `-----END SSH HOST KEY KEYS-----` from the instance's
system log (EC2 → instance → Actions → Monitor and troubleshoot → Get system log), or, from a
machine you trust, the output of the command below. Host names inside don't matter; the
workflow pins the keys to `SERVER_HOST`.

```bash
ssh-keyscan <SERVER_HOST> 2>/dev/null
```

## New server (first time, or after moving cloud accounts)

A deploy never installs anything on the server; `deploy/setup-server.sh` does that once.

1. Launch Ubuntu 24.04 and paste the whole of `deploy/setup-server.sh` as **User data**
   (EC2 → Launch instance → Advanced details). It runs on first boot and installs Docker,
   nginx and certbot, adds swap and creates `~/seedite`; progress is in
   `/var/log/cloud-init-output.log`. nginx is set up only if it isn't installed yet, so
   re-running the script on an existing server never changes its nginx config.
   On a server that is already running, run it by hand instead:
   `scp deploy/setup-server.sh ubuntu@<host>:~ && ssh ubuntu@<host> 'sudo bash ~/setup-server.sh'`.
2. Add the deploy key's public half to the deploy user's `~/.ssh/authorized_keys`.
3. Update `SERVER_HOST`, `SERVER_KNOWN_HOSTS` and `SERVER_SSH_KEY`, then run the workflow on
   `main` (Actions → CI / Deploy → Run workflow). If first-boot setup is still running, the
   deploy waits for it.
4. Allow the server's IP in the database's network access list (for example MongoDB Atlas),
   or the deploy's health check fails (`db` not connected) and rolls back.
5. Test the server directly, before DNS points at it:
   `curl -H 'Host: api.seedite.in' http://<server ip>/api/health`
6. Point the DNS A record at the server, wait until it resolves, then add TLS once:
   `sudo certbot --nginx -d api.seedite.in --redirect -m <your email> --agree-tos -n`
   Renewal is automatic (systemd `certbot.timer`).

## Day to day

- **Deploy:** merge to `main`. Prefer times outside live classes.
- **Roll back:** Actions → CI / Deploy → Run workflow (branch `main`) → `image_tag` = the
  full commit SHA of a good deploy. The server also rolls back on its own when a deploy fails its health check.
- **Logs:** `docker logs -f --tail 200 seedite-api`
- **Status:** `docker ps` (shows `healthy`), `curl -s localhost:<PORT>/api/health`
- **History:** `cat ~/seedite/deploys.log`
- **Restart:** `docker restart seedite-api`

## Upload size limit

nginx accepts request bodies up to 25 MB (`/etc/nginx/conf.d/upload-size.conf`, written by
`setup-server.sh` on a new server). Deploys don't touch nginx: to change the limit on a running
server, edit that file, then `sudo nginx -t && sudo systemctl reload nginx`.

## On the server

```
~/seedite/.env         production env (600), rewritten from PROD_ENV_FILE on every deploy
~/seedite/.env.prev    previous env, used by rollback
~/seedite/uploads      persistent uploads (mounted at /app/uploads)
~/seedite/tmp          disk-backed /tmp for large uploads
~/seedite/deploys.log  deploy history
```

Change configuration by editing `PROD_ENV_FILE` and redeploying, never by editing `.env`
on the server (the next deploy overwrites it).
