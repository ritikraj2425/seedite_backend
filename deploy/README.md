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

`SERVER_KNOWN_HOSTS` lets the deploy refuse a spoofed server. From a machine you trust, run
the command below and paste its whole output into the secret (the host name inside it doesn't
matter; the workflow pins the keys to `SERVER_HOST`):

```bash
ssh-keyscan <SERVER_HOST> 2>/dev/null
```

## New server (first time, or after moving cloud accounts)

1. Ubuntu 22.04+ with SSH access for the deploy user.
2. Nothing to install by hand: when Docker isn't usable on the server, the deploy runs
   `deploy/setup-server.sh` with passwordless sudo first (installs Docker, adds swap, creates
   `~/seedite`; never touches nginx, TLS or PM2). To do it by hand instead:
   `scp deploy/setup-server.sh ubuntu@<host>:~ && ssh ubuntu@<host> 'sudo bash ~/setup-server.sh'`.
3. Reverse proxy + TLS (nginx or caddy) to `127.0.0.1:<PORT>`.
4. Update `SERVER_HOST` and `SERVER_KNOWN_HOSTS`, then run the workflow on `main`
   (Actions → CI / Deploy → Run workflow).
5. Test the server directly, then switch DNS.

The first deploy on the old PM2 server stops the PM2 app `Backendapi`, starts the container,
and puts PM2 back automatically if the container can't start or is unhealthy. Existing
`uploads/` are hard-linked into `~/seedite/uploads` (no extra disk). TLS stays with nginx +
Certbot exactly as before; nginx should proxy to `http://127.0.0.1:5000`.

## Day to day

- **Deploy:** merge to `main`. Prefer times outside live classes.
- **Roll back:** Actions → CI / Deploy → Run workflow → `image_tag` = the full commit SHA
  of a good deploy. The server also rolls back on its own when a deploy fails its health check.
- **Logs:** `docker logs -f --tail 200 seedite-api`
- **Status:** `docker ps` (shows `healthy`), `curl -s localhost:<PORT>/api/health`
- **History:** `cat ~/seedite/deploys.log`
- **Restart:** `docker restart seedite-api`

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
