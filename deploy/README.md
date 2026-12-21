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
   adds swap and creates `~/seedite`; progress is in `/var/log/cloud-init-output.log`.
   On a server that is already running, run it by hand instead:
   `scp deploy/setup-server.sh ubuntu@<host>:~ && ssh ubuntu@<host> 'sudo bash ~/setup-server.sh'`.
2. Add the deploy key's public half to the deploy user's `~/.ssh/authorized_keys`.
3. Update `SERVER_HOST`, `SERVER_KNOWN_HOSTS` and `SERVER_SSH_KEY`, then run the workflow on
   `main` (Actions → CI / Deploy → Run workflow). If first-boot setup is still running, the
   deploy waits for it.
4. Reverse proxy + TLS (nginx + Certbot) to `http://127.0.0.1:<PORT>`. Certbot needs DNS to
   point at the server first.
5. Test the server directly, then switch DNS.

## Day to day

- **Deploy:** merge to `main`. Prefer times outside live classes.
- **Roll back:** Actions → CI / Deploy → Run workflow (branch `main`) → `image_tag` = the
  full commit SHA of a good deploy. The server also rolls back on its own when a deploy fails its health check.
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
