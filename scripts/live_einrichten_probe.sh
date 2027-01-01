#!/usr/bin/env bash
set -euo pipefail
SKRIPT="$(realpath "$1")"; IMAGE="${2:-supabase/postgres:17.6.1.136}"
T="$(mktemp -d)"; export HERMES_HOME="$T/home"; REPO="$T/demo"; A="$HERMES_HOME/cache/live-einrichten/demo"
trap 'docker rm -f live-probe-db >/dev/null 2>&1 || true; rm -rf "$T"' EXIT
fehler() { echo "PROBE ROT: $*" >&2; exit 1; }
db() { docker exec -i live-probe-db psql -U supabase_admin -d postgres -qtAX -v ON_ERROR_STOP=1 "$@"; }
als() { docker run --rm --network host "$IMAGE" psql "$1" -qtAX -v ON_ERROR_STOP=1 -c "$2"; }

docker run -d --name live-probe-db -p 127.0.0.1:55432:5432 -e POSTGRES_PASSWORD=probe "$IMAGE" >/dev/null
ok=0; for _ in $(seq 90); do
  if docker run --rm --network host "$IMAGE" pg_isready -h 127.0.0.1 -p 55432 -U postgres >/dev/null 2>&1; then ok=$((ok+1)); else ok=0; fi
  [ $ok -ge 3 ] && break; sleep 2; done
[ $ok -ge 3 ] || fehler "Datenbank wird nicht bereit"
db -c "select 1 from auth.users limit 0" >/dev/null || fehler "auth.users fehlt im Image"
db -c "create extension if not exists pg_stat_statements" >/dev/null

db >/dev/null <<'SQL'
create schema fremd;
create table fremd.geheim (id int primary key, owner_id uuid, text text);
alter table fremd.geheim enable row level security;
create policy alle on fremd.geheim for all to authenticated using (true) with check (true);
grant usage on schema fremd to authenticated; grant all on fremd.geheim to authenticated;
insert into fremd.geheim values (1, gen_random_uuid(), 'fremde Daten');
create table public.rechnungen (id int primary key); insert into public.rechnungen values (1);
grant all on public.rechnungen to anon, authenticated;
SQL

mkdir -p "$REPO/supabase/migrations"
printf 'name: "${APP:?}"\nservices:\n  app:\n    environment:\n      APP_SCHEMA: "${APP_SCHEMA:?}"\n      SUPABASE_URL: "${SUPABASE_URL:?}"\n      SUPABASE_PUBLISHABLE_KEY: "${SUPABASE_PUBLISHABLE_KEY:?}"\n      MIGRATE_DATABASE_URL: "${MIGRATE_DATABASE_URL:?}"\n      X: "${REPO:?}${APP_HOST:?}${SUPABASE_NETZ:-supabase_default}"\n' > "$REPO/compose.yml"
echo "create schema if not exists probe;" > "$REPO/supabase/migrations/001.sql"
git -C "$REPO" init -q && git -C "$REPO" remote add origin https://github.com/o/probe.git

plan() { python3 -I "$SKRIPT" plan --repo-dir "$REPO" --db-host 127.0.0.1 "$@" > "$T/plan.txt"; }
url() { sed -n 's/^MIGRATE_DATABASE_URL=//p' "$A/stack.env" | sed 's/@127.0.0.1:5432/@127.0.0.1:55432/'; }
ausf() { python3 -I "$SKRIPT" ausfuehren --sql "$A/$1" --db-container live-probe-db; }

plan
[ "$(stat -c %a "$A/einrichten.sql")" = 600 ] || fehler "einrichten.sql nicht 0600"
for v in APP APP_SCHEMA SUPABASE_URL SUPABASE_PUBLISHABLE_KEY MIGRATE_DATABASE_URL REPO APP_HOST; do
  grep -q "^$v=" "$A/stack.env" || fehler "stack.env ohne $v"; done
PW="$(url | sed -E 's#^postgres://[^:]+:([^@]+)@.*#\1#')"
grep -qF "$PW" "$A/einrichten.sql" && fehler "Klartext-Passwort in einrichten.sql"
if plan 2>/dev/null; then fehler "zweiter plan ohne --ersetzen hätte abbrechen müssen"; fi
for s in public auth storage; do
  if python3 -I "$SKRIPT" plan --repo-dir "$REPO" --app x$s --schema $s >/dev/null 2>&1; then fehler "reserviertes Schema $s angenommen"; fi
done
python3 -I "$SKRIPT" plan --repo-dir "$REPO" --app xfremd --schema fremd --db-host 127.0.0.1 >/dev/null
if python3 -I "$SKRIPT" ausfuehren --sql "$HERMES_HOME/cache/live-einrichten/xfremd/einrichten.sql" --db-container live-probe-db >/dev/null 2>&1; then
  fehler "Einrichten auf fremdes Schema hätte abbrechen müssen"; fi
[ "$(db -c "select pg_get_userbyid(nspowner) from pg_namespace where nspname='fremd'")" != fremd_migrate ] || fehler "fremdes Schema übernommen"
[ "$(db -c "select count(*) from pg_roles where rolname='fremd_migrate'")" = 0 ] || fehler "Rolle trotz Abbruch angelegt"

ausf einrichten.sql >/dev/null || fehler "einrichten.sql scheitert"
U1="$(url)"
if ! als "$U1" "select 1" >/dev/null 2>"$T/login.err"; then
  sed 's/:[A-Za-z0-9_-]\{30,\}@/:***@/' "$T/login.err" >&2
  db -c "select rolname, left(rolpassword, 20), rolcanlogin from pg_authid where rolname = 'probe_migrate'" >&2
  db -c "show password_encryption" >&2; db -c "select type, database, user_name, address, auth_method from pg_hba_file_rules" >&2
  fehler "Login mit Klartext-Passwort (SCRAM-Prüfwert) klappt nicht"
fi
[ "$(db -c "select count(*) from pg_stat_statements where query like '%$PW%'")" = 0 ] || fehler "Passwort in pg_stat_statements"
als "$U1" "
  create schema if not exists probe;
  create table if not exists probe.schema_migrations (datei text primary key);
  create table probe.notiz (id bigint generated always as identity primary key,
    owner_id uuid not null default auth.uid() references auth.users(id), text text);
  alter table probe.notiz enable row level security;
  create policy lesen on probe.notiz for select to authenticated using (owner_id = (select auth.uid()));
  create policy schreiben on probe.notiz for insert to authenticated with check (owner_id = (select auth.uid()));
  grant select, insert on probe.notiz to authenticated;" >/dev/null || fehler "Migration als probe_migrate scheitert"
docker run --rm --network host -e PGPASSWORD="$PW" "$IMAGE" \
  pg_dump -h 127.0.0.1 -p 55432 -U probe_migrate -d postgres -n probe -Fc -f /tmp/probe.dump 2>"$T/dump.err" \
  || { cat "$T/dump.err" >&2; fehler "pg_dump als probe_migrate (migrate.sh) scheitert"; }
A1=$(db -c "insert into auth.users (id, aud, role, email) values (gen_random_uuid(), 'authenticated', 'authenticated', 'a@p.de') returning id")
B1=$(db -c "insert into auth.users (id, aud, role, email) values (gen_random_uuid(), 'authenticated', 'authenticated', 'b@p.de') returning id")
jwt() { echo "select set_config('request.jwt.claim.sub', '$1', false), set_config('request.jwt.claims', '{\"sub\":\"$1\",\"role\":\"authenticated\"}', false); set role authenticated;"; }
db -c "$(jwt "$A1") insert into probe.notiz (text) values ('a')" >/dev/null || fehler "authenticated kann nicht einfügen"
[ "$(db -c "$(jwt "$A1") select count(*) from probe.notiz" | tail -1)" = 1 ] || fehler "RLS: A sieht eigene Notiz nicht"
[ "$(db -c "$(jwt "$B1") select count(*) from probe.notiz" | tail -1)" = 0 ] || fehler "RLS: B sieht Notiz von A"
if als "$U1" "select set_config('request.jwt.claims','{\"sub\":\"x\"}',false); select * from fremd.geheim" >/dev/null 2>&1; then fehler "probe_migrate liest fremd.geheim"; fi
if als "$U1" "truncate public.rechnungen" >/dev/null 2>&1; then fehler "probe_migrate leert public.rechnungen"; fi
if als "$U1" "set role authenticated" >/dev/null 2>&1; then fehler "probe_migrate kann authenticated werden"; fi
fremd_rechte=$(db -c "select n.nspname || '.' || c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where c.relkind in ('r','p','v','m','f') and n.nspname not in ('pg_catalog','information_schema','probe')
    and (n.nspname, c.relname) not in (('extensions','pg_stat_statements'), ('extensions','pg_stat_statements_info'))
    and (has_table_privilege('probe_migrate', c.oid, 'select') or has_table_privilege('probe_migrate', c.oid, 'insert')
      or has_table_privilege('probe_migrate', c.oid, 'update') or has_table_privilege('probe_migrate', c.oid, 'delete')
      or has_table_privilege('probe_migrate', c.oid, 'truncate'))
  union all select n.nspname || ' (create)' from pg_namespace n where n.nspname not in ('probe', 'pg_temp_1', 'pg_toast_temp_1')
    and n.nspname not like 'pg_temp%' and n.nspname not like 'pg_toast_temp%' and has_schema_privilege('probe_migrate', n.oid, 'create')
  order by 1")
[ -z "$fremd_rechte" ] || { echo "$fremd_rechte" >&2; fehler "probe_migrate hat Rechte außerhalb des eigenen Schemas (Liste oben)"; }

plan --ersetzen
if ausf einrichten.sql >/dev/null 2>&1; then fehler "zweites Einrichten hätte abbrechen müssen"; fi
als "$U1" "select 1" >/dev/null || fehler "altes Passwort gilt nicht mehr"
plan --ersetzen --altes-passwort; ausf einrichten.sql >/dev/null || fehler "--altes-passwort scheitert"
als "$U1" "select 1" >/dev/null || fehler "altes Passwort nach --altes-passwort ungültig"
plan --ersetzen --neues-passwort; ausf einrichten.sql >/dev/null || fehler "--neues-passwort scheitert"
U2="$(url)"
als "$U2" "select 1" >/dev/null || fehler "neues Passwort gilt nicht"
if als "$U1" "select 1" >/dev/null 2>&1; then fehler "altes Passwort gilt noch"; fi

if ausf rueckweg.sql >/dev/null 2>&1; then fehler "Rückweg hätte bei Tabelle abbrechen müssen"; fi
als "$U2" "drop table probe.notiz; create type probe.st as enum ('a')" >/dev/null
db -c "alter table public.rechnungen add column st probe.st" >/dev/null
if ausf rueckweg.sql >/dev/null 2>&1; then fehler "Rückweg hätte beim Typ abbrechen müssen"; fi
db -c "select st from public.rechnungen" >/dev/null || fehler "Rückweg hat fremde Spalte gelöscht"
db -c "alter table public.rechnungen drop column st" >/dev/null; als "$U2" "drop type probe.st" >/dev/null
ausf rueckweg.sql >"$T/rw.out" 2>&1 || { cat "$T/rw.out" >&2; fehler "Rückweg ohne Objekte scheitert"; }
[ "$(db -c "select count(*) from pg_roles where rolname = 'probe_migrate'")" = 0 ] || fehler "Rolle noch da"
[ "$(db -c "select count(*) from pg_namespace where nspname = 'probe'")" = 0 ] || fehler "Schema noch da"
[ "$(db -c "select text from fremd.geheim")" = "fremde Daten" ] || fehler "fremde App beschädigt"
echo "PROBE GRÜN: Sperren (reserviert, fremdes Schema, zweiter Plan), SCRAM ohne Klartext, Migration + pg_dump + RLS,"
echo "  Trennung der Apps (Matrix aller fremden Tabellen), Rolle vorhanden/alt/neu, Rückweg mit Abbruch bei Objekten, fremde App unberührt"
