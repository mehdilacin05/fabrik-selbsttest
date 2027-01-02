ARG NODE_IMAGE=node:26-alpine

FROM ${NODE_IMAGE} AS abhaengigkeiten
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --ignore-scripts

FROM ${NODE_IMAGE} AS bauen
WORKDIR /app
COPY --from=abhaengigkeiten /app/node_modules ./node_modules
COPY . .
ENV NEXT_TELEMETRY_DISABLED=1
RUN npx next build

FROM ${NODE_IMAGE} AS laufzeit
WORKDIR /app
ARG GIT_SHA=unbekannt
ENV NODE_ENV=production NEXT_TELEMETRY_DISABLED=1 PORT=3000 HOSTNAME=0.0.0.0 GIT_SHA=${GIT_SHA}
RUN rm -rf /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/corepack \
      /usr/local/bin/npm /usr/local/bin/npx /usr/local/bin/corepack /opt/yarn* /usr/local/bin/yarn* \
 && ! command -v npm && ! command -v npx && ! command -v corepack \
 && apk upgrade --no-cache \
 && apk add --no-cache postgresql17-client \
 && install -d -o node -g node /backup
COPY --from=bauen --chown=node:node /app/.next/standalone ./
COPY --from=bauen --chown=node:node /app/.next/static ./.next/static
COPY --from=bauen --chown=node:node /app/public ./public
COPY --chown=node:node supabase/migrations ./migrations
COPY --chown=node:node scripts/migrate.sh ./migrate.sh
USER node
EXPOSE 3000
HEALTHCHECK --interval=10s --timeout=5s --retries=12 \
  CMD node -e "fetch('http://127.0.0.1:3000/health').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))"
CMD ["sh", "-c", "sh /app/migrate.sh && unset MIGRATE_DATABASE_URL && exec node server.js"]
