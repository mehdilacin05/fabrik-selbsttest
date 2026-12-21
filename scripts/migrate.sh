#!/bin/sh
set -eu
if [ "${MIGRATE:-an}" = "aus" ]; then echo "migrate: aus (CI: Supabase CLI hat die Migrationen schon eingespielt)"; exit 0; fi
: "${MIGRATE_DATABASE_URL:?MIGRATE_DATABASE_URL fehlt (Nutzer mit Rechten auf das App-Schema)}"
: "${APP_SCHEMA:?APP_SCHEMA fehlt (eigenes Schema dieser App)}"
DB="$MIGRATE_DATABASE_URL"
psql "$DB" -qtAX -v ON_ERROR_STOP=1 -c "create schema if not exists \"$APP_SCHEMA\";
  create table if not exists \"$APP_SCHEMA\".schema_migrations (datei text primary key, am timestamptz default now());"
neu=""
for f in /app/migrations/*.sql; do
  [ -e "$f" ] || continue
  n=$(basename "$f")
  da=$(psql "$DB" -qtAX -c "select 1 from \"$APP_SCHEMA\".schema_migrations where datei = '$n'")
  [ "$da" = "1" ] || neu="$neu $f"
done
if [ -z "$neu" ]; then echo "migrate: nichts zu tun"; exit 0; fi
mkdir -p /backup
stempel=$(date -u +%Y%m%dT%H%M%SZ)
pg_dump "$DB" -n "$APP_SCHEMA" -Fc -f "/backup/$APP_SCHEMA-$stempel.dump"
ls -1t /backup/"$APP_SCHEMA"-*.dump | tail -n +6 | xargs -r rm -f
for f in $neu; do
  n=$(basename "$f")
  echo "migrate: $n"
  { echo "set lock_timeout = '5s';"; cat "$f";
    echo "insert into \"$APP_SCHEMA\".schema_migrations(datei) values ('$n');"; } \
    | psql "$DB" -qX -1 -v ON_ERROR_STOP=1
done
