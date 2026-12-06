# DM Samurai — one image for the API (which also serves the built Vue app) and the worker.
#   docker build -t dmsamurai:local .
#   container command: "api" (default) or "worker"

ARG NODE_VERSION=24

# ---------- build ----------
FROM node:${NODE_VERSION}-bookworm-slim AS build
WORKDIR /src
RUN corepack enable

# install dependencies first (cached unless lockfile/manifests change)
COPY pnpm-lock.yaml pnpm-workspace.yaml package.json ./
COPY apps/api/package.json apps/api/
COPY apps/worker/package.json apps/worker/
COPY apps/web/package.json apps/web/
COPY packages/shared/package.json packages/shared/
RUN pnpm install --frozen-lockfile

# build everything (web build output must land in apps/api/public)
COPY . .
RUN pnpm -r build

# production-only node_modules for the runtime image
RUN pnpm deploy --filter=@dmsamurai/api --prod /out/api \
 && pnpm deploy --filter=@dmsamurai/worker --prod /out/worker

# ---------- runtime ----------
FROM node:${NODE_VERSION}-bookworm-slim AS runtime
ENV NODE_ENV=production
WORKDIR /app

# tini: proper signal handling so `docker compose stop` shuts down cleanly
RUN apt-get update \
 && apt-get install -y --no-install-recommends tini ca-certificates \
 && rm -rf /var/lib/apt/lists/*

COPY --from=build /out/api        /app/api
COPY --from=build /out/worker     /app/worker
COPY --from=build /src/db         /app/db
COPY deploy/docker-entrypoint.sh  /usr/local/bin/docker-entrypoint.sh
RUN chmod +x /usr/local/bin/docker-entrypoint.sh

# vehicle photos (a volume in docker-compose.yml); owned by the app user
RUN mkdir -p /app/data/uploads && chown -R node:node /app/data

# never run as root
USER node
EXPOSE 3000
ENTRYPOINT ["/usr/bin/tini", "--", "docker-entrypoint.sh"]
CMD ["api"]
