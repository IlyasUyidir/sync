.PHONY: help reset demo up e2e test test-core admin psql logs secrets docker
.DEFAULT_GOAL := help

SECRETS := postgres_password authenticator_password sync_ops_password sync_backup_password jwt_secret

help:
	@echo "make reset   delete the local database and build it again with the june demo data (all its data is lost)"
	@echo "make demo    load a demo scenario into a fresh database (SCENARIO=june; CHECKPOINT=1 keeps it as sync_june_0)"
	@echo "make up      start the API and the app: https://localhost (rebuilds the app when web/ changed)"
	@echo "make e2e     run the end-to-end tests against the running stack (needs CHECKPOINT=1 once: make demo CHECKPOINT=1)"
	@echo "make test    run the database tests, on copies of the database (one file: make test FILE=c08)"
	@echo "make test-core  run the core tests on a database of the core migrations only (C16-3)"
	@echo "make admin EMAIL=… NAME='…'  add the first sysadmin of a new installation (asks for a temporary password)"
	@echo "make psql    open the database as superuser"
	@echo "make logs    follow the database log"

# C14.1 (the scenario joins when it exists)
reset: docker secrets
	docker compose down --volumes --remove-orphans
	docker compose up --detach --build --wait db
	docker compose run --rm migrate
	@$(MAKE) --no-print-directory demo
	@$(MAKE) --no-print-directory test

# C14.19: on a database that is still in live mode (a fresh `make reset` without it). The API is stopped meanwhile: a
# checkpoint copies `sync`, which nothing may be connected to then.
demo: docker secrets
	@docker compose up --detach --wait db
	@docker compose stop api >/dev/null 2>&1 || true
	@docker compose run --rm -T --entrypoint sh -e SYNC_CHECKPOINT=$(CHECKPOINT) migrate /db/demo/load.sh $(or $(SCENARIO),june)
	@$(MAKE) --no-print-directory up

# P2.11: api once the migrations ran, then web
up: docker secrets
	@docker compose up --detach --build --wait api web
	@echo "Sync is running: https://$${SYNC_HOST:-localhost}"

# P4.3, P1: against the running stack; the identity tests use the checkpoint sync_june_0 (make demo CHECKPOINT=1)
e2e: up
	@cd web && SYNC_URL="https://$${SYNC_HOST:-localhost}" SYNC_PSQL='docker compose -f ../compose.yaml exec -T db psql -U postgres' npx playwright test $(FILE)

test: docker secrets
	@sh scripts/trace.sh
	@docker compose --progress quiet up --detach --build --wait db
	@docker compose --progress quiet exec -T -e PGOPTIONS='-c client_min_messages=warning' db dropdb -U postgres --if-exists --force sync_test
	@docker compose --progress quiet run --rm -T -e PGDATABASE=sync_test migrate > /dev/null
	@docker compose --progress quiet run --rm -T test $(FILE)

# C16-3: core alone builds a working database
test-core: docker secrets
	@docker compose --progress quiet up --detach --build --wait db
	@docker compose --progress quiet exec -T -e PGOPTIONS='-c client_min_messages=warning' db dropdb -U postgres --if-exists --force sync_test
	@docker compose --progress quiet run --rm -T -e PGDATABASE=sync_test -e SYNC_CORE=1 migrate > /dev/null
	@docker compose --progress quiet run --rm -T -e SYNC_CORE=1 test $(FILE)

# C2.18: the password is typed without echo and reaches the container through the environment, never a command line
admin: docker secrets
	@[ -n "$(EMAIL)" ] && [ -n "$(NAME)" ] || { echo "Usage: make admin EMAIL=you@company.ma NAME='Your Name'"; exit 1; }
	@docker compose up --detach --wait db
	@printf 'Temporary password (12 to 72 characters): '; stty -echo; IFS= read -r pw; printf '\nAgain: '; IFS= read -r pw2; stty echo; echo; \
	  [ "$$pw" = "$$pw2" ] || { echo "The two passwords differ; nothing was changed"; exit 1; }; \
	  SYNC_ADMIN_EMAIL='$(EMAIL)' SYNC_ADMIN_NAME='$(NAME)' SYNC_ADMIN_PASSWORD="$$pw" \
	  docker compose run --rm -T --entrypoint sh -e SYNC_ADMIN_EMAIL -e SYNC_ADMIN_NAME -e SYNC_ADMIN_PASSWORD migrate /db/admin.sh

psql: docker secrets
	@docker compose up --detach --wait db
	@docker compose exec db psql -U postgres -d sync

logs: docker secrets
	@docker compose exec db sh -c 'tail -n 50 -F /var/log/sync/*.json'

# P2.4: each file is written once, without a final newline, and never replaced
secrets:
	@umask 077; mkdir -p secrets; for s in $(SECRETS); do \
	  [ -s secrets/$$s ] || { v=$$(openssl rand -hex 32) && printf '%s' "$$v" > secrets/$$s; } || exit 1; \
	done
	@# P2.6: PostgREST reads its connection, with the authenticator's password, from a file
	@umask 077; [ -s secrets/api_db_uri ] || printf 'postgres://authenticator:%s@db:5432/sync' "$$(cat secrets/authenticator_password)" > secrets/api_db_uri

docker:
	@docker info >/dev/null 2>&1 || { echo "Docker is not running. Open Docker Desktop, wait until it is ready, then try again."; exit 1; }
