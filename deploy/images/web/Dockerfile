# syntax=docker/dockerfile:1
#
# The web app, ghcr.io/invex-games/passel-web: SvelteKit's static build served by Caddy on plain HTTP, port 8080.
# TLS, HSTS and the routing of /api end at the server's own Caddy (deploy/caddy/passel.link.caddy), which proxies
# everything else here. Build it from the repository's root, as the PublishImages target does:
#
#   docker build -f deploy/images/web/Dockerfile --build-arg VERSION=<semver> --build-arg REVISION=<commit> .

# The Node in .node-version and the npm in package.json's packageManager
FROM node:26.13.1-trixie-slim AS build

RUN npm install --global npm@12.2.3

WORKDIR /src

# Install on its own layer: the lock file and every workspace's package.json, then only what the web app needs
COPY package.json package-lock.json ./
COPY packages/core/package.json packages/core/
COPY packages/ui/package.json packages/ui/
COPY apps/web/package.json apps/web/
COPY apps/extension/package.json apps/extension/
RUN npm ci --workspace @passel/web --include-workspace-root --no-audit --no-fund

COPY packages/ packages/
COPY apps/web/ apps/web/

# The image's version, which the app's error reports carry (PASSEL_VERSION, read by apps/web/vite.config.ts). Declared
# after the install and the copies, so a new version doesn't invalidate their layers
ARG VERSION=0.0.0-local

# The same build as BuildWeb's, type checks included
RUN PASSEL_VERSION="$VERSION" npm run build --workspace @passel/web

FROM caddy:2-alpine

ARG VERSION=0.0.0-local
ARG REVISION=unknown

# The base image gives caddy the capability to bind ports below 1024, which this image never does. A binary with a
# file capability can't start in a container that drops every capability, as the compose file's do, so it goes
RUN setcap -r /usr/bin/caddy

COPY deploy/images/web/Caddyfile /etc/caddy/Caddyfile
COPY --from=build /src/apps/web/build/ /srv/

# Any user but root; the site stays root's, read only to the server
USER 1000:1000
EXPOSE 8080

HEALTHCHECK --interval=10s --timeout=5s --start-period=10s --retries=6 CMD ["wget", "--spider", "-q", "http://127.0.0.1:8080/"]

CMD ["caddy", "run", "--config", "/etc/caddy/Caddyfile", "--adapter", "caddyfile"]

LABEL org.opencontainers.image.source="https://github.com/Invex-Games/passel" \
      org.opencontainers.image.url="https://github.com/Invex-Games/passel" \
      org.opencontainers.image.documentation="https://github.com/Invex-Games/passel/blob/main/docs/deploying.md" \
      org.opencontainers.image.licenses="MIT AND Apache-2.0" \
      org.opencontainers.image.title="passel-web" \
      org.opencontainers.image.description="The Passel web app and its privacy and terms pages, served by Caddy" \
      org.opencontainers.image.version="$VERSION" \
      org.opencontainers.image.revision="$REVISION"
