#!/usr/bin/env python3
"""Live-Version einer App auf der geteilten Supabase des Servers vorbereiten (Messlauf 5: V23, V24). Nur Standardbibliothek.

Warum: Live nutzt die Supabase des Servers (eigenes Schema je App, andere Apps daneben). Rolle, Schema, Rechte,
Daten-API-Freigabe und die Werte für den Stack waren Handarbeit in Produktion; die Werteliste war unvollständig.

  plan       (Hermes, ohne Zugang zur Produktion) liest compose.yml (alle `${VAR:?}` = Pflicht, `${VAR:-x}` = optional),
             Schema aus den Migrationen, Repo aus git, DB-Host und Netz der Server-Supabase (docker inspect, falls lesbar).
             Schreibt nach $HERMES_HOME/cache/live-einrichten/<app>/ (0700/0600, nicht im Backup, nie ins Repo); gibt es
             die Ablage schon, nur mit --ersetzen (sonst gälte stack.env nicht mehr zum gesetzten Passwort):
               einrichten.sql   eine Transaktion, Abbruch = nichts geändert: Schema gibt es schon und gehört nicht der
                                Rolle → Abbruch; Rolle <schema>_migrate gibt es schon → Abbruch (--altes-passwort lässt
                                sie, --neues-passwort setzt ein neues). Passwort nur als SCRAM-Prüfwert, nie im Klartext.
                                Rechte genau wie die Staging-Vorlage: keine Mitgliedschaft in anon/authenticated (sonst
                                liest die Rolle direkt in der Datenbank die Daten anderer Apps).
               stack.env        Block für Portainer (Advanced mode): alle Pflichtwerte, MIGRATE_DATABASE_URL (Klartext)
               rueckweg.sql     nur wenn Schema und Rolle nichts außer schema_migrations besitzen; ohne cascade
             und gibt die Schritte für den Menschen aus.
  pruefen    nur lesend: Daten-API gibt das Schema frei (docker inspect des REST-Containers); mit --supabase-url und
             SUPABASE_PUBLISHABLE_KEY in der Umgebung zusätzlich echte Anfrage an /rest/v1 mit Accept-Profile.
  ausfuehren (Mensch auf dem Server, nach ausdrücklichem Ja) spielt eine SQL-Datei per `docker exec -i <db> psql` ein.

Aufruf: live_einrichten.py plan --repo-dir <repo> [--supabase-url https://…] [--neues-passwort | --altes-passwort] [--ersetzen]
        live_einrichten.py pruefen --schema <schema> [--supabase-url https://…]
        live_einrichten.py ausfuehren --sql <datei> [--db-container supabase_postgres] [--db-nutzer supabase_admin]
"""
import argparse, base64, hashlib, hmac, json, os, re, secrets, subprocess, sys, urllib.error, urllib.request
from pathlib import Path

HOME = Path(os.environ.get("HERMES_HOME", "/opt/data"))
RE_PFLICHT = re.compile(r"\$\{([A-Za-z_][A-Za-z0-9_]*):\?")
RE_OPTIONAL = re.compile(r"\$\{([A-Za-z_][A-Za-z0-9_]*):-([^}]*)\}")
RE_SCHEMA = re.compile(r'create\s+schema\s+(?:if\s+not\s+exists\s+)?"?([A-Za-z_][A-Za-z0-9_]*)"?', re.I)
NAME = re.compile(r"[a-z][a-z0-9_]{0,40}")  # Schema: nur so (fullmatch), dann im SQL ohne Quoting sicher
APP = re.compile(r"[a-z0-9][a-z0-9-]{0,40}")
# Schemas von Postgres und Supabase: nie einer App geben (Eigentümerwechsel bräche die Supabase aller Apps)
RESERVIERT = re.compile(r"(public|auth|storage|extensions|realtime|vault|net|cron|graphql|graphql_public|pgbouncer"
                        r"|information_schema|pg_.*|pgmq.*|supabase_.*|_realtime|_analytics|pgsodium.*)")
FEHLT = "<bitte eintragen>"


def lauf(*cmd, timeout=30, eingabe=None):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, input=eingabe)
    except (OSError, subprocess.TimeoutExpired) as e:
        return subprocess.CompletedProcess(cmd, 1, "", str(e))


def variablen(compose: str) -> tuple[list[str], dict[str, str]]:
    pflicht = list(dict.fromkeys(RE_PFLICHT.findall(compose)))
    optional = {k: v for k, v in RE_OPTIONAL.findall(compose) if k not in pflicht}
    return pflicht, optional


def schema_aus(repo: Path) -> str:
    gefunden = {m.lower() for f in sorted((repo / "supabase" / "migrations").glob("*.sql"))
                for m in RE_SCHEMA.findall(f.read_text("utf-8", errors="replace"))}
    return gefunden.pop() if len(gefunden) == 1 else ""


def repo_aus_git(repo: Path) -> str:
    url = lauf("git", "-C", str(repo), "remote", "get-url", "origin").stdout.strip()
    m = re.search(r"github\.com[:/]([^/]+/[^/.]+?)(?:\.git)?$", url)
    return m.group(1).lower() if m else ""


def docker_env(container: str) -> dict[str, str]:
    r = lauf("docker", "inspect", container, "--format", "{{json .Config.Env}}")
    try:
        return dict(z.split("=", 1) for z in json.loads(r.stdout) if "=" in z) if r.returncode == 0 else {}
    except ValueError:
        return {}


def server_supabase() -> dict[str, str]:
    """REST-Container, DB-Host, freigegebene Schemas, Netz der Server-Supabase (über den Docker von Hermes, lesend).
    Leer, wenn nicht lesbar oder nicht eindeutig."""
    r = lauf("docker", "ps", "--format", '{{.Names}}\t{{.Image}}\t{{.Label "com.docker.compose.project"}}')
    zeilen = [z.split("\t") for z in r.stdout.splitlines() if r.returncode == 0 and z.count("\t") == 2]
    nicht_staging = [z for z in zeilen if not z[2].endswith("-staging")]
    rest = [z[0] for z in nicht_staging if z[1].split("@")[0].rsplit(":", 1)[0] == "postgrest/postgrest"]
    db = [z[0] for z in nicht_staging if z[1].split("@")[0].rsplit(":", 1)[0] == "supabase/postgres"]
    out = {}
    if len(rest) == 1:
        env = docker_env(rest[0])  # nur zwei Werte daraus; die Umgebung enthält auch Geheimnisse, nie ausgeben
        out["rest"] = rest[0]
        if "PGRST_DB_SCHEMAS" in env:
            out["schemas"] = ",".join(x.strip() for x in env["PGRST_DB_SCHEMAS"].split(",") if x.strip())
        m = re.search(r"@([^:/@]+)(?::(\d+))?/", env.get("PGRST_DB_URI", ""))
        if m:
            out["db_host"], out["db_port"] = m.group(1), m.group(2) or "5432"
    if len(db) == 1:
        out["db"] = db[0]
        i = lauf("docker", "inspect", db[0], "--format", "{{json .NetworkSettings.Networks}}")
        try:
            netze = list(json.loads(i.stdout) or {}) if i.returncode == 0 else []
        except ValueError:
            netze = []
        if len(netze) == 1:
            out["netz"] = netze[0]
    return out


def host_pfad(p: Path) -> str:
    """Pfad von p auf dem Server (längster passender Bind-Mount von Hermes), sonst p selbst."""
    r = lauf("docker", "inspect", os.uname().nodename, "--format",
             '{{range .Mounts}}{{.Destination}}\t{{.Source}}{{"\\n"}}{{end}}')
    passend = []
    for z in r.stdout.splitlines() if r.returncode == 0 else []:
        ziel, _, quelle = z.partition("\t")
        if ziel and quelle and (str(p) + "/").startswith(ziel.rstrip("/") + "/"):
            passend.append((len(ziel.rstrip("/")), quelle))
    if not passend:
        return str(p)
    n, quelle = max(passend)
    return quelle + str(p)[n:]


def scram(passwort: str) -> str:
    """SCRAM-SHA-256-Prüfwert wie Postgres (RFC 7677): Login mit dem Klartext klappt, das SQL enthält ihn nicht
    (pg_stat_statements, log_statement=ddl). Passwort aus token_urlsafe: ASCII, SASLprep ändert nichts."""
    salz = secrets.token_bytes(16)
    gesalzen = hashlib.pbkdf2_hmac("sha256", passwort.encode(), salz, 4096)
    client = hmac.new(gesalzen, b"Client Key", hashlib.sha256).digest()
    server = hmac.new(gesalzen, b"Server Key", hashlib.sha256).digest()
    b = lambda x: base64.b64encode(x).decode()
    return f"SCRAM-SHA-256$4096:{b(salz)}${b(hashlib.sha256(client).digest())}:{b(server)}"


def einrichten_sql(schema: str, pruefwert: str | None, neues_passwort: bool = False) -> str:
    """Eine Transaktion. Rechte wie die Staging-Vorlage (compose.staging.yml, fabrik_rollen). pruefwert None: Rolle
    muss es geben, Passwort bleibt."""
    rolle = f"{schema}_migrate"
    if pruefwert is None:
        rollen_teil = (f"do $do$ begin if not exists (select from pg_roles where rolname = '{rolle}') then "
                       f"raise exception 'Rolle {rolle} fehlt: plan ohne --altes-passwort erzeugen'; end if; end $do$;")
    elif neues_passwort:
        rollen_teil = (f"do $do$ begin if not exists (select from pg_roles where rolname = '{rolle}') then "
                       f"raise exception 'Rolle {rolle} fehlt: plan ohne --neues-passwort erzeugen'; end if; end $do$;\n"
                       f"alter role {rolle} with login password '{pruefwert}';")
    else:
        rollen_teil = (f"do $do$ begin if exists (select from pg_roles where rolname = '{rolle}') then raise exception "
                       f"'Rolle {rolle} gibt es schon: nichts geändert, die stack.env dieses Plans gilt NICHT. plan "
                       f"--ersetzen --altes-passwort (Passwort bleibt) oder --neues-passwort'; end if; end $do$;\n"
                       f"create role {rolle} login password '{pruefwert}';")
    return "\n".join([
        f"-- Live-Einrichtung {schema} (live_einrichten.py). Als supabase_admin; eine Transaktion.",
        "\\set ON_ERROR_STOP on", "begin;",
        f"do $do$ begin if exists (select from pg_namespace n where n.nspname = '{schema}' and pg_get_userbyid(n.nspowner)"
        f" <> '{rolle}') then raise exception 'Schema {schema} gibt es schon und gehört nicht {rolle}: nichts geändert "
        f"(anderer App-Name?)'; end if; end $do$;",
        rollen_teil,
        f"create schema if not exists {schema} authorization {rolle};",
        f"grant usage on schema auth to {rolle};",
        f"grant references (id) on auth.users to {rolle};",
        f"grant create on database postgres to {rolle};",
        f"grant usage on schema {schema} to anon, authenticated, service_role;",
        "commit;", ""])


def rueckweg_sql(schema: str) -> str:
    """Nur wenn die Rolle nichts besitzt außer ihrem Schema mit schema_migrations; ohne cascade und ohne drop owned:
    bleibt etwas übrig, scheitert der Befehl statt etwas Fremdes mitzunehmen."""
    rolle = f"{schema}_migrate"
    return "\n".join([
        f"-- Rückweg Live-Einrichtung {schema}. Abbruch (nichts geändert), sobald die App etwas angelegt hat. Als supabase_admin.",
        "\\set ON_ERROR_STOP on", "begin;",
        "do $do$ declare r oid; s oid; begin",
        f"  select oid into r from pg_roles where rolname = '{rolle}';",
        f"  select oid into s from pg_namespace where nspname = '{schema}';",
        f"  if r is null or s is null then raise exception 'Rolle {rolle} oder Schema {schema} fehlt'; end if;",
        f"  if (select nspowner from pg_namespace where oid = s) <> r then raise exception 'Schema {schema} gehört nicht {rolle}'; end if;",
        f"  if exists (select from pg_namespace where nspowner = r and oid <> s) then raise exception '{rolle} besitzt weitere Schemas'; end if;",
        "  if exists (select from pg_class where (relowner = r or relnamespace = s)",  # Indizes/Toast hängen an Tabellen
        "             and relkind not in ('i', 'I', 't') and relname <> 'schema_migrations')",
        "     or exists (select from pg_proc where proowner = r or pronamespace = s)",
        "     or exists (select from pg_type where (typowner = r or typnamespace = s) and typrelid = 0 and typelem = 0)",
        f"  then raise exception 'App hat in {schema} Tabellen, Funktionen oder Typen (oder {rolle} besitzt sie anderswo): kein Rückweg per Skript'; end if;",
        "end $do$;",
        f"drop table if exists {schema}.schema_migrations;",
        f"drop schema {schema};",
        f"revoke create on database postgres from {rolle};",
        f"revoke references (id) on auth.users from {rolle};",
        f"revoke usage on schema auth from {rolle};",
        f"drop role {rolle};", "commit;", ""])


def schreib_geheim(p: Path, text: str) -> None:
    p.parent.mkdir(parents=True, exist_ok=True)
    p.parent.chmod(0o700)
    fd = os.open(p, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    os.fchmod(fd, 0o600)  # vorhandene Datei behält sonst ihre alten Rechte
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write(text)


def plan(a) -> int:
    repo = Path(a.repo_dir).resolve()
    compose = (repo / "compose.yml").read_text("utf-8") if (repo / "compose.yml").is_file() else ""
    if not compose:
        print(f"Abbruch: {repo / 'compose.yml'} fehlt (Live-Vorlage aus dem Gerüst)."); return 2
    pflicht, optional = variablen(compose)
    schema = a.schema or schema_aus(repo)
    if not NAME.fullmatch(schema or "") or RESERVIERT.fullmatch(schema):
        print(f"Abbruch: Schema {schema or '?'} nicht eindeutig aus supabase/migrations, ungültig oder von Postgres/"
              "Supabase reserviert: eigenes Schema der App mit --schema angeben."); return 2
    app = a.app or re.sub(r"[^a-z0-9-]", "-", repo.name.lower())
    if not APP.fullmatch(app):
        print(f"Abbruch: App-Name {app!r} ungültig (a-z, 0-9, -)."); return 2
    ordner = HOME / "cache" / "live-einrichten" / app
    if ordner.exists() and not a.ersetzen:
        print(f"Abbruch: Ablage {ordner} gibt es schon (älterer Plan, evtl. schon eingespielt). Ist sie erledigt: löschen. "
              "Sonst plan --ersetzen (das alte stack.env gilt dann nicht mehr)."); return 2
    srv = server_supabase()
    host, port = a.db_host or srv.get("db_host", ""), srv.get("db_port", "5432")
    rolle = f"{schema}_migrate"
    passwort = None if a.altes_passwort else secrets.token_urlsafe(32)  # nur A-Z a-z 0-9 - _
    werte = {"APP": app, "APP_SCHEMA": schema, "REPO": repo_aus_git(repo) or FEHLT, "APP_HOST": a.app_host or FEHLT,
             "SUPABASE_URL": a.supabase_url or FEHLT,
             "SUPABASE_PUBLISHABLE_KEY": "<öffentlicher Schlüssel (ANON_KEY) der Server-Supabase>",
             "MIGRATE_DATABASE_URL": (f"postgres://{rolle}:{passwort}@{host or '<DB-Host>'}:{port}/postgres" if passwort
                                      else f"<postgres://{rolle}:<bisheriges Passwort>@{host or '<DB-Host>'}:{port}/postgres>")}
    fehlen = [v for v in pflicht if v not in werte]
    zeilen = [f"{v}={werte.get(v, FEHLT)}" for v in pflicht]
    if srv.get("netz") and srv["netz"] != optional.get("SUPABASE_NETZ", srv["netz"]):
        zeilen.append(f"SUPABASE_NETZ={srv['netz']}")
    schreib_geheim(ordner / "einrichten.sql", einrichten_sql(schema, scram(passwort) if passwort else None, a.neues_passwort))
    schreib_geheim(ordner / "stack.env", "\n".join(zeilen) + "\n")
    schreib_geheim(ordner / "rueckweg.sql", rueckweg_sql(schema))
    alt = srv.get("schemas")
    neu_schemas = ",".join(dict.fromkeys([x for x in (alt or "").split(",") if x] + [schema]))
    db = srv.get("db", "<Container der Server-Datenbank>")
    h = host_pfad(ordner)
    print("\n".join([
        f"Live-Plan für {app} (Schema {schema}, Rolle {rolle}) liegt in {h}/ (Ordner 0700 für den Hermes-Nutzer; nicht im "
        "Backup, nie ins Repo).",
        f"Pflichtwerte laut compose.yml: {', '.join(pflicht)}."
        + (f" Unbekannt für dieses Skript, bitte selbst füllen: {', '.join(fehlen)}." if fehlen else ""),
        *([] if host else ["DB-Host der Server-Supabase nicht lesbar: in stack.env bei MIGRATE_DATABASE_URL <DB-Host> ersetzen."]),
        "", "Auf dem Server (Shell), nach deinem Ja, in dieser Reihenfolge:",
        "1. Rolle, Schema, Rechte (eine Transaktion; Abbruch ändert nichts):",
        f"   docker exec -i {db} psql -U supabase_admin -d postgres < {h}/einrichten.sql",
        "2. Daten-API: im Portainer-Stack der Server-Supabase PGRST_DB_SCHEMAS setzen und den Stack aktualisieren "
        "(REST startet kurz neu, betrifft alle Apps für Sekunden). Das erste Schema bleibt der Standard:",
        f"   PGRST_DB_SCHEMAS={neu_schemas if alt else 'public,<bisherige Schemas>,' + schema}",
        f"3. Stack {app} in Portainer anlegen (Compose path compose.yml), Environment variables (Advanced mode) = Inhalt von "
        f"{h}/stack.env; Werte mit „<…>“ vorher ersetzen.",
        "", "In Hermes:",
        f"4. Prüfen: live_einrichten.py pruefen --schema {schema}" + (f" --supabase-url {a.supabase_url}" if a.supabase_url else ""),
        f"5. Ablage löschen (stack.env enthält das Passwort; danach steht es nur noch in Portainer): rm -r {ordner}",
        f"Rückweg (nur solange die App nichts angelegt hat): docker exec -i {db} psql -U supabase_admin -d postgres < "
        f"{h}/rueckweg.sql, dann {schema} aus PGRST_DB_SCHEMAS nehmen.",
    ] + ([] if passwort else ["Hinweis: --altes-passwort: MIGRATE_DATABASE_URL selbst mit dem bisherigen Passwort eintragen."])))
    return 0


def pruefen(a) -> int:
    if not NAME.fullmatch(a.schema or ""):
        print("Abbruch: --schema fehlt oder ungültig."); return 2
    befunde, ok = [], []
    srv = server_supabase()
    if "schemas" in srv:
        (ok if a.schema in srv["schemas"].split(",") else befunde).append(
            f"PGRST_DB_SCHEMAS von {srv['rest']}: {srv['schemas'] or '(leer)'}")
    else:
        befunde.append("Freigabe der Daten-API nicht lesbar (REST-Container oder PGRST_DB_SCHEMAS): von Hand prüfen")
    key = os.environ.get("SUPABASE_PUBLISHABLE_KEY", "")
    if a.supabase_url and key:
        anfrage = urllib.request.Request(a.supabase_url.rstrip("/") + "/rest/v1/", headers={
            "apikey": key, "Authorization": f"Bearer {key}", "Accept-Profile": a.schema})
        try:
            with urllib.request.urlopen(anfrage, timeout=20) as r:
                ok.append(f"Daten-API antwortet für {a.schema}: HTTP {r.status}")
        except urllib.error.HTTPError as e:
            text = e.read().decode("utf-8", "replace")[:200]
            befunde.append(f"Daten-API für {a.schema}: HTTP {e.code} {text}")
        except (urllib.error.URLError, OSError) as e:
            befunde.append(f"Daten-API nicht erreichbar: {e}")
    else:  # Freigabe per Env kann von einer Rollen-Einstellung (pgrst.db_schemas) überdeckt sein: nur echte Anfrage zählt
        befunde.append("Echte Anfrage an die Daten-API nicht gemacht (--supabase-url und SUPABASE_PUBLISHABLE_KEY nötig)")
    print("\n".join([f"✓ {x}" for x in ok] + [f"✗ {x}" for x in befunde]) or "nichts geprüft")
    return 1 if befunde else 0


def ausfuehren(a) -> int:
    sql = Path(a.sql)
    if not sql.is_file():
        print(f"Abbruch: {sql} fehlt."); return 2
    r = lauf("docker", "exec", "-i", a.db_container, "psql", "-U", a.db_nutzer, "-d", "postgres",
             timeout=120, eingabe=sql.read_text("utf-8"))  # wie der Befehl des Menschen: ON_ERROR_STOP steht in der Datei
    print((r.stdout + r.stderr).strip() or "ok")
    return r.returncode


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=(__doc__ or "").split("\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("plan")
    p.add_argument("--repo-dir", required=True); p.add_argument("--schema"); p.add_argument("--app")
    p.add_argument("--app-host"); p.add_argument("--supabase-url"); p.add_argument("--db-host")
    p.add_argument("--ersetzen", action="store_true", help="vorhandene Ablage überschreiben")
    g = p.add_mutually_exclusive_group()
    g.add_argument("--altes-passwort", action="store_true", help="Rolle gibt es schon, Passwort nicht ändern")
    g.add_argument("--neues-passwort", action="store_true", help="Rolle gibt es schon, neues Passwort setzen")
    q = sub.add_parser("pruefen")
    q.add_argument("--schema", required=True); q.add_argument("--supabase-url")
    x = sub.add_parser("ausfuehren")
    x.add_argument("--sql", required=True); x.add_argument("--db-container", default="supabase_postgres")
    x.add_argument("--db-nutzer", default="supabase_admin")
    a = ap.parse_args(argv)
    return {"plan": plan, "pruefen": pruefen, "ausfuehren": ausfuehren}[a.cmd](a)


if __name__ == "__main__":
    sys.exit(main())
