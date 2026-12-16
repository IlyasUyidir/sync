.PHONY: help reset test test-core psql logs secrets docker
.DEFAULT_GOAL := help

SECRETS := postgres_password authenticator_password sync_ops_password sync_backup_password jwt_secret

help:
	@echo "make reset   delete the local database and build it again (all its data is lost)"
	@echo "make test    run the database tests, on copies of the database (one file: make test FILE=c08)"
	@echo "make test-core  run the core tests on a database of the core migrations only (C16-3)"
	@echo "make psql    open the database as superuser"
	@echo "make logs    follow the database log"

# C14.1 (the scenario joins when it exists)
reset: docker secrets
	docker compose down --volumes --remove-orphans
	docker compose up --detach --build --wait db
	docker compose run --rm migrate
	@$(MAKE) --no-print-directory test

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

docker:
	@docker info >/dev/null 2>&1 || { echo "Docker is not running. Open Docker Desktop, wait until it is ready, then try again."; exit 1; }
