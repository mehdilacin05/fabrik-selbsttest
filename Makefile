SHELL := bash
.SHELLFLAGS := -eu -o pipefail -c
.DEFAULT_GOAL := check
.PHONY: check secrets aenderung format lint lint-dateien typecheck test test-rot testdb e2e audit image image-groesse

TESTDB_IMAGE ?= supabase/postgres:17.6.1.136
AUTH_IMAGE   ?= supabase/gotrue:v2.197.0
TESTDB_PORT  ?= 54329
TESTDB       := testdb-$(TESTDB_PORT)
DOCKER_REMOTE := $(filter tcp://% ssh://%,$(DOCKER_HOST))
DOCKER_TCP    := $(patsubst tcp://%,%,$(filter tcp://%,$(DOCKER_HOST)))
TESTDB_HOST  ?= $(if $(DOCKER_TCP),$(firstword $(subst :, ,$(DOCKER_TCP))),127.0.0.1)
TESTDB_BIND  ?= $(if $(DOCKER_TCP),0.0.0.0,127.0.0.1)
export DATABASE_URL ?= postgresql://postgres:postgres@$(TESTDB_HOST):$(TESTDB_PORT)/postgres
export BASE_URL ?= http://localhost:3000

GITLEAKS_IMAGE := ghcr.io/gitleaks/gitleaks:v8.30.1@sha256:c00b6bd0aeb3071cbcb79009cb16a60dd9e0a7c60e2be9ab65d25e6bc8abbb7f
GITLEAKS ?= $(shell command -v gitleaks 2>/dev/null)

check: secrets aenderung format lint typecheck test

BASIS ?= origin/$(or $(GITHUB_BASE_REF),main)
ZWEIG ?= $(GITHUB_HEAD_REF)
aenderung:
	python3 -I scripts/pruefe_aenderung.py . --basis $(BASIS) $(if $(ZWEIG),--zweig $(ZWEIG))

secrets:
	@if [ -n "$(GITLEAKS)" ]; then $(GITLEAKS) git --redact --no-banner .; \
	elif [ -z "$(DOCKER_REMOTE)" ]; then docker run --rm -v "$(CURDIR):/repo" -w /repo $(GITLEAKS_IMAGE) git --redact --no-banner .; \
	else echo "gitleaks fehlt. Entfernter Docker sieht dieses Verzeichnis nicht (kein Bind-Mount): Release-Binärdatei mit Prüfsumme installieren." >&2; exit 1; fi

format:
	npx prettier --check .

lint:
	npx eslint . --max-warnings 0 --report-unused-disable-directives

lint-dateien:
	@js="$(filter %.ts %.tsx %.js %.jsx %.mjs %.cjs,$(DATEIEN))"; if [ -n "$$js" ]; then npx eslint --max-warnings 0 $$js; fi
	@alle="$(filter %.ts %.tsx %.js %.jsx %.mjs %.cjs %.json %.md %.yml %.yaml %.css,$(DATEIEN))"; if [ -n "$$alle" ]; then npx prettier --check $$alle; fi

typecheck:
	npx next typegen >/dev/null
	npx tsc --noEmit

test: testdb
	npx vitest run

testdb:
	docker rm -f $(TESTDB) >/dev/null 2>&1 || true
	docker run -d --rm --name $(TESTDB) -e POSTGRES_PASSWORD=postgres \
	  -p $(TESTDB_BIND):$(TESTDB_PORT):5432 $(TESTDB_IMAGE) >/dev/null
	for _ in $$(seq 60); do docker exec $(TESTDB) pg_isready -q -U postgres -h 127.0.0.1 && break; sleep 2; done
	docker exec $(TESTDB) pg_isready -q -U postgres -h 127.0.0.1
	docker run --rm --network container:$(TESTDB) -e API_EXTERNAL_URL=http://localhost \
	  -e GOTRUE_DB_DRIVER=postgres -e GOTRUE_SITE_URL=http://localhost -e GOTRUE_JWT_SECRET=test-secret-at-least-32-characters \
	  -e DATABASE_URL=postgres://supabase_auth_admin:postgres@127.0.0.1:5432/postgres $(AUTH_IMAGE) auth migrate >/dev/null
	for f in supabase/migrations/*.sql supabase/seed.sql; do \
	  if [ -f "$$f" ]; then docker exec -i $(TESTDB) psql -q -U postgres -d postgres -v ON_ERROR_STOP=1 < "$$f"; fi; \
	done

test-rot:
	@t=$$(git diff --name-only --diff-filter=AM $(BASIS)...HEAD | grep -E '\.(test|spec)\.[cm]?[jt]sx?$$' | grep -vE '^(e2e|tests/akzeptanz)/' || true); \
	if [ -z "$$t" ]; then echo "test-rot: keine neuen Unit-/Integrationstests"; exit 0; fi; \
	d=$$(mktemp -d); git worktree add -q --detach "$$d" $$(git merge-base HEAD $(BASIS)); ln -s "$(CURDIR)/node_modules" "$$d/node_modules"; \
	for f in $$t; do mkdir -p "$$d/$$(dirname $$f)"; cp "$$f" "$$d/$$f"; done; \
	gruen=""; for f in $$t; do (cd "$$d" && npx vitest run "$$f" >/dev/null 2>&1) && gruen="$$gruen $$f"; done; \
	if [ -n "$$gruen" ]; then r=1; echo "test-rot: schon gegen den alten Stand grün, prüft also nichts Neues:$$gruen" >&2; \
	else r=0; echo "test-rot ok: jede neue Testdatei scheitert gegen den alten Stand (Grund prüft der Prüfer)"; fi; \
	git worktree remove --force "$$d"; exit $$r

KOMMA := ,
E2E_BERICHT ?= e2e-ergebnis.json
E2E_CI_ARGS := $(if $(CI),--retries=1 --reporter=list$(KOMMA)html$(KOMMA)json)
e2e:
	rm -f "$(E2E_BERICHT)"
	PLAYWRIGHT_JSON_OUTPUT_FILE="$(CURDIR)/$(E2E_BERICHT)" PLAYWRIGHT_JSON_OUTPUT_NAME="$(E2E_BERICHT)" PLAYWRIGHT_HTML_OPEN=never \
	  npx playwright test $(E2E_CI_ARGS) $(E2E_ARGS)

audit:
	npm audit --omit=dev --audit-level=high

image:
	docker build --build-arg GIT_SHA=$$(git rev-parse HEAD) -t $(notdir $(CURDIR)):lokal .

IMAGE_MAX_MB ?= 250
image-groesse: image
	@mb=$$(( $$(docker image inspect -f '{{.Size}}' $(notdir $(CURDIR)):lokal) / 1000000 )); \
	echo "Image $$mb MB (Grenze $(IMAGE_MAX_MB) MB)"; [ $$mb -le $(IMAGE_MAX_MB) ] || { echo "zu groß: schwere Abhängigkeit oder falsche Stufe im Laufzeit-Image" >&2; exit 1; }

APP_CONTAINER ?= app
E2E_FALLBACK_ERLAUBT ?=
.PHONY: e2e-ohne-fallback
e2e-ohne-fallback:
	$(MAKE) e2e E2E_ARGS="$(E2E_ARGS)"
	@t=$$(docker logs $(APP_CONTAINER) 2>&1 | grep -E '(^|[^A-Za-z])FALLBACK [a-z0-9-]+' || true); \
	for g in $(E2E_FALLBACK_ERLAUBT); do t=$$(printf '%s\n' "$$t" | grep -vE "FALLBACK $$g( |$$)" || true); done; \
	t=$$(printf '%s\n' "$$t" | sed '/^$$/d'); \
	if [ -n "$$t" ]; then echo "e2e-ohne-fallback: App hat Fallbacks benutzt:" >&2; printf '%s\n' "$$t" | sort | uniq -c >&2; exit 1; fi; \
	echo "e2e-ohne-fallback ok: kein FALLBACK im App-Log"
