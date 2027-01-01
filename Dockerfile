# syntax=docker/dockerfile:1
# Seedite API production image.
#
# Base images are pinned by tag AND digest so every build starts from the same bytes.
# Dependabot (.github/dependabot.yml) opens PRs when newer digests are published.
# Both stages use the same Alpine release so the copied node binary links against
# the same musl/libstdc++.

# ---------- Stage 1: production dependencies ----------
FROM node:24.24.0-alpine3.24@sha256:0a86784c21bbebb1d901d01fcfb06659da580c0d7e81a712d93e4fa2fb3a89f0 AS deps
WORKDIR /app
COPY package.json package-lock.json ./
# Prod deps only, exactly as locked; no install scripts (none of our deps need them).
# This stage is discarded, so the npm cache never reaches the final image.
RUN npm ci --omit=dev --ignore-scripts --no-audit --no-fund \
 && find node_modules -type f \( -name "*.md" -o -name "*.d.ts" -o -name "*.d.mts" \
      -o -name "*.d.cts" -o -name "*.map" \) -delete

# ---------- Stage 2: runtime ----------
# Plain Alpine + the node binary only: no npm, npx or yarn in the final image.
FROM alpine:3.25@sha256:deacde40308b959536d03736c06b3d40e090189155a25fe244ec5c606cf9dc2e AS runtime

ARG VERSION=dev
LABEL org.opencontainers.image.title="seedite-api" \
      org.opencontainers.image.description="Seedite education platform API" \
      org.opencontainers.image.version="${VERSION}"

ENV NODE_ENV=production \
    PORT=5000

# - apk upgrade: pick up Alpine security fixes released after the base digest was pinned.
# - libstdc++/libgcc/libatomic: shared libs the node binary links against (libatomic from Node 26).
# - tini: PID 1 that forwards SIGTERM to node and reaps zombies.
# - fixed unprivileged default user. deploy/deploy.sh runs the container as the host's
#   deploy user instead, so it can read the mounted .env and write the uploads dir.
# Alpine drops old package revisions, so exact apk version pins would break rebuilds.
# hadolint ignore=DL3018
RUN apk upgrade --no-cache \
 && apk add --no-cache libstdc++ libgcc libatomic tini \
 && addgroup -S -g 10001 app \
 && adduser -S -D -H -u 10001 -G app -s /sbin/nologin app

COPY --from=deps /usr/local/bin/node /usr/local/bin/node

WORKDIR /app
# Explicit allowlist of what ships (root-owned, read-only for the app user).
COPY --from=deps /app/node_modules ./node_modules
COPY package.json server.js ./
COPY config ./config
COPY controllers ./controllers
COPY middleware ./middleware
COPY models ./models
COPY routes ./routes
COPY utils ./utils

USER 10001:10001
EXPOSE 5000

# Healthy only when the API answers AND MongoDB is connected (/api/health returns 200 either way).
HEALTHCHECK --interval=30s --timeout=5s --start-period=30s --retries=3 \
  CMD ["node", "-e", "fetch('http://127.0.0.1:'+(process.env.PORT||5000)+'/api/health').then(r=>r.json()).then(b=>process.exit(b.db==='connected'?0:1)).catch(()=>process.exit(1))"]

ENTRYPOINT ["/sbin/tini", "--"]
CMD ["node", "server.js"]
