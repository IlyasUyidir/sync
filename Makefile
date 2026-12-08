.PHONY: help reset psql logs secrets docker
.DEFAULT_GOAL := help

SECRETS := postgres_password authenticator_password sync_ops_password sync_backup_password jwt_secret

help:
	@echo "make reset   delete the local database and build it again (all its data is lost)"
	@echo "make psql    open the database as superuser"
	@echo "make logs    follow the database log"

# C14.1 (the scenario and the tests join when they exist)
reset: docker secrets
	docker compose down --volumes --remove-orphans
	docker compose up --detach --build --wait db
	docker compose run --rm migrate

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
